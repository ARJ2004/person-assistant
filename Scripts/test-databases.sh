#!/bin/bash
# Starts real database servers for the tests of DatabaseKit, for CI only: it installs them and adds to ~/.ssh/config.
# What the tests need to know is written as NAME=value lines.
# usage: test-databases.sh <empty folder> <file to add the lines to>
set -euo pipefail
[ -n "${CI:-}" ] || { echo "This changes the Mac it runs on, so it only runs on CI." >&2; exit 1; }
mkdir -p "$1"
dir=$(cd "$1" && pwd) lines=$2
export HOMEBREW_NO_AUTO_UPDATE=1 HOMEBREW_NO_INSTALL_CLEANUP=1 HOMEBREW_NO_INSTALLED_DEPENDENTS_CHECK=1 LC_ALL=en_US.UTF-8
# MariaDB first: its first start reads the settings that MySQL puts down, and stops at them.
# Homebrew also calls it a failure that the two can't both have their programs in the usual place. They're used where they are.
for name in mariadb@11.4 postgresql@17 mysql@8.4 pgbouncer; do
  brew install -q "$name" > "$dir/brew.txt" 2>&1 || [ -d "$(brew --prefix "$name")/bin" ] || { tail -40 "$dir/brew.txt"; exit 1; }
done
postgres=$(brew --prefix postgresql@17)/bin mysql=$(brew --prefix mysql@8.4)/bin maria=$(brew --prefix mariadb@11.4)/bin
# Only for these servers, which nobody else can reach. Its signs are ones that often break connection strings.
password='Zx9-very%secret'
# Shows a server's own words when it doesn't start.
until_it_answers() {
  for _ in $(seq 60); do "${@:2}" >/dev/null 2>&1 && return; sleep 0.5; done
  echo "No answer from the server of $1"; tail -30 "$1"; exit 1
}

# An authority of our own, and a certificate for localhost.
cd "$dir"
cat > tls.cnf <<'TLS'
[req]
distinguished_name = name
[name]
[authority]
basicConstraints = critical, CA:TRUE
keyUsage = critical, keyCertSign, cRLSign
[server]
basicConstraints = CA:FALSE
extendedKeyUsage = serverAuth
subjectAltName = DNS:localhost
TLS
openssl req -x509 -newkey rsa:2048 -nodes -days 30 -subj "/CN=Test authority" -config tls.cnf -extensions authority -keyout ca.key -out ca.crt 2>/dev/null
openssl req -new -newkey rsa:2048 -nodes -subj "/CN=localhost" -config tls.cnf -keyout server.key -out server.csr 2>/dev/null
openssl x509 -req -in server.csr -CA ca.crt -CAkey ca.key -CAcreateserial -days 30 -extfile tls.cnf -extensions server -out server.crt 2>/dev/null
chmod 600 server.key

printf %s "$password" > password
for name in tls plain; do
  "$postgres/initdb" -D "postgres-$name" -U owner --pwfile=password --auth=scram-sha-256 -E UTF8 --locale=C > /dev/null
  port=55432; [ $name = tls ] || port=55433
  { echo "port = $port"; echo "listen_addresses = 'localhost'"; echo "unix_socket_directories = ''"; } >> "postgres-$name/postgresql.conf"
  [ $name = plain ] || { echo "ssl = on"; echo "ssl_cert_file = '$dir/server.crt'"; echo "ssl_key_file = '$dir/server.key'"; } >> "postgres-$name/postgresql.conf"
  "$postgres/pg_ctl" -D "postgres-$name" -l "postgres-$name.txt" -w start > /dev/null || { cat "postgres-$name.txt"; exit 1; }
  export PGPASSWORD=$password
  "$postgres/psql" -q -h localhost -p $port -U owner -d postgres -c "CREATE DATABASE orders" -c "CREATE ROLE reader LOGIN PASSWORD '$password'"
done

# A pooler that gives each transaction another connection.
echo "\"owner\" \"$password\"" > pooler-users
cat > pooler.ini <<POOLER
[databases]
orders = host=127.0.0.1 port=55432 dbname=orders
[pgbouncer]
listen_addr = 127.0.0.1
listen_port = 56432
unix_socket_dir =
auth_type = scram-sha-256
auth_file = $dir/pooler-users
pool_mode = transaction
default_pool_size = 3
logfile = $dir/pooler.txt
pidfile = $dir/pooler.pid
POOLER
"$(brew --prefix pgbouncer)/bin/pgbouncer" -q -d pooler.ini

users="CREATE DATABASE orders CHARACTER SET utf8mb4; CREATE USER owner@'%' IDENTIFIED BY '$password'; GRANT ALL ON *.* TO owner@'%' WITH GRANT OPTION;
  CREATE USER reader@'%' IDENTIFIED BY '$password'; GRANT SELECT ON orders.* TO reader@'%';"
settings=(--no-defaults --bind-address=127.0.0.1 --skip-name-resolve --default-time-zone=+00:00 --ssl-ca="$dir/ca.crt" --ssl-cert="$dir/server.crt" --ssl-key="$dir/server.key")
"$mysql/mysqld" --no-defaults --initialize-insecure --datadir="$dir/mysql" > mysql.txt 2>&1 || { cat mysql.txt; exit 1; }
nohup "$mysql/mysqld" "${settings[@]}" --datadir="$dir/mysql" --port=53306 --socket=/tmp/pa-mysql.sock --mysqlx=OFF --log-bin-trust-function-creators=1 >> mysql.txt 2>&1 &
until_it_answers mysql.txt "$mysql/mysqladmin" --no-defaults -u root -S /tmp/pa-mysql.sock ping
"$mysql/mysql" --no-defaults -u root -S /tmp/pa-mysql.sock -e "$users"
"$maria/mariadb-install-db" --no-defaults --basedir="$(brew --prefix mariadb@11.4)" --datadir="$dir/mariadb" --auth-root-authentication-method=normal --skip-test-db > mariadb.txt 2>&1 || { cat mariadb.txt; exit 1; }
nohup "$maria/mariadbd" "${settings[@]}" --datadir="$dir/mariadb" --port=53307 --socket=/tmp/pa-mariadb.sock >> mariadb.txt 2>&1 &
until_it_answers mariadb.txt "$maria/mariadb-admin" --no-defaults -u root -S /tmp/pa-mariadb.sock ping
"$maria/mariadb" --no-defaults -u root -S /tmp/pa-mariadb.sock -e "$users"
# One without encryption, as older ones are.
"$maria/mariadb-install-db" --no-defaults --basedir="$(brew --prefix mariadb@11.4)" --datadir="$dir/mariadb-plain" --auth-root-authentication-method=normal --skip-test-db > mariadb-plain.txt 2>&1 || { cat mariadb-plain.txt; exit 1; }
nohup "$maria/mariadbd" --no-defaults --bind-address=127.0.0.1 --skip-name-resolve --skip-ssl --datadir="$dir/mariadb-plain" --port=53308 --socket=/tmp/pa-mariadb-plain.sock >> mariadb-plain.txt 2>&1 &
until_it_answers mariadb-plain.txt "$maria/mariadb-admin" --no-defaults --skip-ssl -u root -S /tmp/pa-mariadb-plain.sock ping
"$maria/mariadb" --no-defaults --skip-ssl -u root -S /tmp/pa-mariadb-plain.sock -e "$users"

# A host to reach the first server through, one whose key nobody knows, and one that doesn't let this Mac in.
ssh-keygen -q -t ed25519 -N "" -f host-key
ssh-keygen -q -t ed25519 -N "" -f user-key
cp user-key.pub authorized
echo "[127.0.0.1]:52222 $(cut -d' ' -f1,2 host-key.pub)" > known-hosts
cat > sshd.conf <<SSHD
Port 52222
ListenAddress 127.0.0.1
HostKey $dir/host-key
AuthorizedKeysFile $dir/authorized
PidFile $dir/sshd.pid
StrictModes no
UsePAM no
PasswordAuthentication no
KbdInteractiveAuthentication no
SSHD
/usr/sbin/sshd -f "$dir/sshd.conf" -E "$dir/sshd.txt"
mkdir -p ~/.ssh && chmod 700 ~/.ssh
for name in pa-test pa-test-unknown-key pa-test-no-key; do
  echo "Host $name"; echo "  HostName 127.0.0.1"; echo "  Port 52222"; echo "  IdentitiesOnly yes"
  [ $name = pa-test-no-key ] && echo "  IdentityFile $dir/none" || echo "  IdentityFile $dir/user-key"
  [ $name = pa-test-unknown-key ] && echo "  UserKnownHostsFile /dev/null" || echo "  UserKnownHostsFile $dir/known-hosts"
done >> ~/.ssh/config
chmod 600 ~/.ssh/config
ssh -o BatchMode=yes pa-test true || { cat "$dir/sshd.txt"; exit 1; }

cat >> "$lines" <<LINES
TEST_DATABASES=1
TEST_CERTIFICATE=$dir/ca.crt
TEST_POSTGRES_PORT=55432
TEST_PLAIN_POSTGRES_PORT=55433
TEST_PGBOUNCER_PORT=56432
TEST_MYSQL_PORT=53306
TEST_MARIADB_PORT=53307
TEST_PLAIN_MARIADB_PORT=53308
TEST_SSH_HOST=pa-test
LINES
echo "PostgreSQL, PgBouncer, MySQL, MariaDB and SSH are ready"
