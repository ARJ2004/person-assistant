@testable import AssistantCore
import XCTest

final class ConnectionTextTests: XCTestCase {
    private func read(_ text: String, folders: [URL] = []) throws -> DatabaseTarget { try ConnectionText.read(text, folders: folders) }

    func testTheFormsPeopleHave() throws {
        let whole = DatabaseTarget(kind: .postgres, host: "db.example.com", port: 5433, database: "orders", user: "reader", password: "p@ss:w/rd", tls: .require)
        for text in ["postgresql://reader:p%40ss%3Aw%2Frd@db.example.com:5433/orders?sslmode=require",
                     "  postgres://reader:p%40ss%3Aw%2Frd@db.example.com:5433/orders?sslmode=require\n",
                     "DATABASE_URL=\"postgresql://reader:p%40ss%3Aw%2Frd@db.example.com:5433/orders?sslmode=require\"",
                     "export DATABASE_URL='postgresql://reader:p@ss:w/rd@db.example.com:5433/orders?sslmode=require';",
                     "postgresql+psycopg2://reader:p%40ss%3Aw%2Frd@db.example.com:5433/orders?sslmode=require",
                     "jdbc:postgresql://db.example.com:5433/orders?user=reader&password=p%40ss%3Aw%2Frd&sslmode=require",
                     "jdbc:postgresql://db.example.com:5433/orders?user=reader&password=p@ss:w/rd&sslmode=require",
                     "host=db.example.com port=5433 dbname=orders user=reader password='p@ss:w/rd' sslmode=require",
                     "dbname = orders user = reader password = p@ss:w/rd host = db.example.com port = 5433 sslmode = require"] {
            XCTAssertEqual(try read(text), whole, text)
        }
        let mysql = DatabaseTarget(kind: .mysql, host: "10.0.0.4", port: 3306, database: "shop", user: "app", password: "x", tls: .prefer)
        for text in ["mysql://app:x@10.0.0.4/shop", "mysql2://app:x@10.0.0.4:3306/shop", "mariadb://app:x@10.0.0.4/shop", "mysql+pymysql://app:x@10.0.0.4/shop",
                     "jdbc:mysql://10.0.0.4:3306/shop?user=app&password=x", "jdbc:mariadb://10.0.0.4/shop?user=app&password=x&useUnicode=true"] {
            XCTAssertEqual(try read(text), mysql, text)
        }
    }

    func testOddPasswordsAndPlaces() throws {
        XCTAssertEqual(try read("postgresql://u:a?b#c@h/d").password, "a?b#c")
        XCTAssertEqual(try read("postgresql://u:100%@h/d").password, "100%", "Not an encoding, so it stays")
        XCTAssertEqual(try read("host=h dbname=d user=u password='it\\'s'").password, "it's")
        XCTAssertNil(try read("postgresql://u@h/d").password)
        let six = try read("postgresql://u:p@[2001:db8::1]:6432/d")
        XCTAssertEqual(six.host, "2001:db8::1")
        XCTAssertEqual(six.port, 6432)
        XCTAssertEqual(try read("postgresql://u:p@one:5432,two:5432/d").host, "one")
        let own = try read("postgresql:///d")
        XCTAssertEqual(own.host, "localhost")
        XCTAssertEqual(own.user, NSUserName())
        XCTAssertEqual(try read("postgresql://u:p@h/d?schema=shop").searchPath, "shop")
        XCTAssertEqual(try read("jdbc:postgresql://h/d?user=u&currentSchema=shop,public").searchPath, "shop,public")
        XCTAssertEqual(try read("postgresql://u:p@h/d?options=-csearch_path%3Dshop").searchPath, "shop")
    }

    func testEncryption() throws {
        for (options, tls) in [("sslmode=disable", DatabaseTarget.TLS.off), ("sslmode=verify-ca", .checkAuthority), ("sslmode=verify-full", .checkAll), ("sslmode=prefer", .prefer),
                               ("", .prefer), ("ssl=true", .require), ("sslaccept=strict", .checkAll)] {
            XCTAssertEqual(try read("postgresql://u:p@h/d?\(options)").tls, tls, options)
        }
        XCTAssertEqual(try read("jdbc:postgresql://h/d?user=u&ssl=true").tls, .checkAll)
        XCTAssertEqual(try read("mysql://u:p@h/d?ssl-mode=REQUIRED").tls, .require)
        XCTAssertEqual(try read("jdbc:mysql://h/d?user=u&sslMode=VERIFY_IDENTITY").tls, .checkAll)
        XCTAssertEqual(try read("jdbc:mysql://h/d?user=u&useSSL=false").tls, .off)
        for (options, tls) in [("ssl=require", DatabaseTarget.TLS.require), ("ssl=verify-full", .checkAll), ("ssl=no-verify", .require), ("ssl=1", .require), ("ssl=false", .off), ("ssl", .require),
                               (#"ssl={"rejectUnauthorized":true}"#, .checkAll), ("ssl=%7B%22rejectUnauthorized%22%3Afalse%7D", .require), ("ssl={}", .require),
                               ("sslmode=verify_full", .checkAll), ("sslmode=allow", .prefer), ("sslmode=require&sslrootcert=system", .checkAll), ("sslaccept=accept_invalid_certs", .prefer)] {
            XCTAssertEqual(try read("postgresql://u:p@h/d?\(options)").tls, tls, options)
        }
        for (options, tls) in [(#"ssl={"rejectUnauthorized":true}"#, DatabaseTarget.TLS.checkAuthority), (#"ssl={"rejectUnauthorized":true,"verifyIdentity":true}"#, .checkAll), ("tls=skip-verify", .require),
                               ("tls=preferred", .prefer), ("ssl_verify_cert=true", .checkAuthority), ("ssl_verify_identity=true", .checkAll), ("sslMode=trust", .require)] {
            XCTAssertEqual(try read("mysql://u:p@h/d?\(options)").tls, tls, options)
        }
        XCTAssertEqual(try read("host=h dbname=d user=u ssl=require").tls, .require)
    }

    /// Going on without encryption would be the opposite of what these ask for.
    func testAnUnknownWishForEncryptionIsRefused() {
        for options in ["sslmode=TOPSECRET", "sslmode=", "ssl=TOPSECRET", "ssl={rejectUnauthorized:true}", "ssl=[1]", "tls=my-setup", "useSSL=TOPSECRET", "requireSSL=perhaps", "sslaccept=sometimes",
                        "verifyServerCertificate=TOPSECRET", "ssl-mode=VERIFY"] {
            for scheme in ["postgresql", "mysql"] {
                XCTAssertThrowsError(try read("\(scheme)://u:p@h/d?\(options)"), options) {
                    XCTAssertTrue($0.localizedDescription.contains("doesn't know the value of"), $0.localizedDescription)
                    XCTAssertFalse($0.localizedDescription.contains("TOPSECRET"))
                }
            }
        }
    }

    func testFiles() throws {
        let folder = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent("files-\(newID())", isDirectory: true)
        try FileManager.default.createDirectory(at: folder.appendingPathComponent("data"), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("data/app.sqlite3"), path = file.standardizedFileURL.resolvingSymlinksInPath().path
        try Data().write(to: file)
        for text in [file.path, "sqlite://\(file.path)", "sqlite:///\(file.path)", "file:\(file.path)", "jdbc:sqlite:\(file.path)", "data/app.sqlite3", "./data/app.sqlite3", "sqlite:///data/app.sqlite3", "file:./data/app.sqlite3"] {
            let target = try read(text, folders: [folder])
            XCTAssertEqual(target.kind, .sqlite, text)
            XCTAssertEqual(target.database, path, text)
        }
        XCTAssertThrowsError(try read("/nowhere/app.sqlite"))
        XCTAssertThrowsError(try read("sqlite::memory:"))
    }

    func testWhatDoesntWorkIsSaidWithoutRepeatingIt() {
        for (text, words) in [
            ("", "Paste the connection string first"), ("orders", "doesn't recognise"), ("https://TOPSECRET@example.com", "address of a web page"),
            ("mongodb://u:TOPSECRET@h/d", "can't read MongoDB yet"), ("jdbc:sqlserver://h;password=TOPSECRET", "can't read SQL Server yet"),
            ("postgresql://u:TOPSECRET@h", "doesn't say which database"), ("mysql://h/d?password=TOPSECRET", "no user name"),
            ("postgresql://u:TOPSECRET@h:notaport/d", "port isn't a number"), ("postgresql://u:TOP SECRET@h h/d", "signs that don't belong"),
            ("host=h dbname=d user=u password='TOPSECRET", "isn't closed"), ("service=TOPSECRET", "service name"),
            ("postgresql://u:TOPSECRET@h/d\nmore", "has to be one line"), ("postgresql://u:TOPSECRET@h/d?sslcert=/a", "certificate of its own")] {
            XCTAssertThrowsError(try read(text), text) {
                XCTAssertTrue($0.localizedDescription.contains(words), "\(text): \($0.localizedDescription)")
                XCTAssertFalse($0.localizedDescription.contains("SECRET"), text)
            }
        }
    }

    func testATargetNeverPrintsItself() throws {
        let target = try read(FakeDatabase.string)
        for text in ["\(target)", String(reflecting: target), String(describing: [target]), "\(Optional(target) as Any)"] { XCTAssertFalse(text.contains("secret"), text) }
        var dumped = ""
        dump(target, to: &dumped)
        XCTAssertFalse(dumped.contains("secret"), dumped)
    }

    func testSSHHosts() throws {
        XCTAssertNil(try ConnectionText.sshHost(nil))
        XCTAssertNil(try ConnectionText.sshHost("  "))
        XCTAssertEqual(try ConnectionText.sshHost(" bastion "), "bastion")
        XCTAssertEqual(try ConnectionText.sshHost("me@bastion.example.com"), "me@bastion.example.com")
        for bad in ["-oProxyCommand=touch /tmp/x", "-v", "a b", "a;b", "$(x)", "a\nb", "a'b"] { XCTAssertThrowsError(try ConnectionText.sshHost(bad), bad) }
    }
}
