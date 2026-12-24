/// What may stand before a bracket in a look-up. A list of what's allowed and not of what's refused, because servers, their
/// extensions and the project's own code add functions that write, wait, reach out or run a query given as a text.
enum KnownFunctions {
    /// Of the server itself, by their plain names.
    static func names(_ kind: DatabaseKind) -> Set<String> {
        switch kind {
        case .postgres: postgres
        case .mysql: mysql
        case .sqlite: sqlite
        }
    }

    /// Words of SQL that a bracket can follow.
    static let words = list("""
        select from where join on using by having limit offset union intersect except with as and or not in is case when then else distinct all any some exists
        values between like ilike rlike regexp glob similar to escape over filter group sets rollup cube within materialized lateral only row array interval div mod xor
        columns nested against match overlaps collate zone for lock index key partition separator fetch first next member of binary ordinality recursive
        """)
    static let aboutTheConnection = list("""
        current_setting inet_server_addr inet_server_port inet_client_addr inet_client_port user current_user session_user system_user current_role connection_id
        pg_show_all_settings
        """)
    /// They turn one JSON value into rows of a name and a value.
    static let pairs = list("json_each json_each_text jsonb_each jsonb_each_text each json_tree")
    /// They take the place of a value inside JSON as a text.
    static let paths = list("""
        json_extract json_value json_query json_exists json_contains_path json_type json_length json_keys json_array_length jsonb_path_exists jsonb_path_match
        jsonb_path_query jsonb_path_query_array jsonb_path_query_first json_extract_path json_extract_path_text jsonb_extract_path jsonb_extract_path_text
        """)
    /// They leave JSON as it is, or say nothing of what's in it. Others could take the names out that tell what to hide.
    static let keepJSON = list("""
        count coalesce nullif ifnull length octet_length pg_typeof pg_column_size typeof cast convert min max array_agg string_agg group_concat lag lead
        first_value last_value
        """)

    private static let types = list("""
        char character varchar varying bpchar nchar nvarchar numeric decimal dec bit varbit time timetz timestamp timestamptz datetime float real double int integer
        int2 int4 int8 float4 float8 bigint smallint tinyint mediumint bool boolean text date year binary varbinary signed unsigned
        """)
    private static let common = types.union(list("""
        count sum avg min max row_number rank dense_rank percent_rank cume_dist ntile lag lead first_value last_value nth_value coalesce nullif cast
        abs ceil ceiling floor round power pow sqrt exp ln log log10 sign mod pi degrees radians sin cos tan asin acos atan atan2 cot
        lower upper length substr substring trim ltrim rtrim replace concat concat_ws char
        """))
    private static let postgres = common.union(list("""
        array_agg string_agg json_agg jsonb_agg json_object_agg jsonb_object_agg bool_and bool_or every bit_and bit_or bit_xor stddev stddev_pop stddev_samp
        variance var_pop var_samp corr percentile_cont percentile_disc mode any_value grouping greatest least num_nulls num_nonnulls
        trunc cbrt div gcd lcm width_bucket random bernoulli system
        initcap char_length character_length octet_length bit_length left right btrim lpad rpad position strpos translate repeat reverse split_part starts_with
        regexp_replace regexp_match regexp_matches regexp_split_to_array regexp_split_to_table regexp_count regexp_instr regexp_like regexp_substr
        string_to_array string_to_table array_to_string format quote_literal quote_ident quote_nullable ascii chr md5 to_hex encode decode overlay normalize
        unaccent similarity word_similarity
        now age date_part date_trunc date_bin extract make_date make_time make_timestamp make_timestamptz make_interval to_char to_date to_timestamp to_number
        clock_timestamp statement_timestamp transaction_timestamp isfinite justify_days justify_hours justify_interval timezone interval
        array_length array_upper array_lower array_ndims array_dims cardinality array_position array_positions array_append array_prepend array_cat array_remove
        array_replace unnest generate_series generate_subscripts isempty lower_inc upper_inc range_merge tsrange tstzrange daterange numrange int4range int8range
        to_json to_jsonb row_to_json array_to_json json_build_object jsonb_build_object json_build_array jsonb_build_array json_object jsonb_object
        json_array_length jsonb_array_length json_typeof jsonb_typeof json_extract_path json_extract_path_text jsonb_extract_path jsonb_extract_path_text
        json_array_elements json_array_elements_text jsonb_array_elements jsonb_array_elements_text json_each json_each_text jsonb_each jsonb_each_text each
        json_object_keys jsonb_object_keys json_strip_nulls jsonb_strip_nulls jsonb_pretty jsonb_path_exists jsonb_path_match jsonb_path_query
        jsonb_path_query_array jsonb_path_query_first jsonb_set jsonb_insert json_to_record jsonb_to_record json_to_recordset jsonb_to_recordset
        json_value json_query json_exists json_table jsonb_exists
        to_tsvector to_tsquery plainto_tsquery phraseto_tsquery websearch_to_tsquery ts_rank ts_rank_cd ts_headline
        pg_typeof version current_database current_schema current_schemas format_type to_regclass to_regtype obj_description col_description
        pg_get_constraintdef pg_get_indexdef pg_get_viewdef pg_get_triggerdef pg_get_functiondef pg_get_expr pg_get_serial_sequence
        pg_get_function_arguments pg_get_function_result pg_relation_size pg_total_relation_size pg_table_size pg_indexes_size pg_size_pretty pg_column_size
        pg_table_is_visible st_x st_y st_astext st_asgeojson st_distance st_dwithin
        """))
    private static let mysql = common.union(list("""
        group_concat json_arrayagg json_objectagg bit_and bit_or bit_xor std stddev stddev_pop stddev_samp var_pop var_samp variance any_value grouping
        if ifnull greatest least isnull truncate log2 rand conv crc32
        lcase ucase char_length character_length octet_length bit_length mid left right lpad rpad locate position instr insert repeat reverse substring_index
        field find_in_set elt format ascii ord hex unhex bin oct strcmp soundex space quote regexp_replace regexp_like regexp_substr regexp_instr
        md5 sha sha1 sha2 to_base64 from_base64 convert
        now curdate current_date current_time current_timestamp curtime localtime localtimestamp sysdate utc_date utc_time utc_timestamp month monthname day
        dayofmonth dayname dayofweek dayofyear week weekday weekofyear yearweek quarter hour minute second microsecond date_add date_sub adddate subdate addtime
        subtime datediff timediff timestampdiff timestampadd date_format time_format str_to_date from_unixtime unix_timestamp extract last_day makedate maketime
        period_add period_diff to_days from_days to_seconds sec_to_time time_to_sec convert_tz
        json_extract json_unquote json_value json_query json_exists json_keys json_length json_type json_valid json_contains json_contains_path json_search
        json_object json_array json_overlaps json_depth json_pretty json_table json_quote json_merge_patch json_merge_preserve json_set json_insert
        json_replace json_remove json_compact json_detailed json_loose
        database schema version bin_to_uuid uuid_to_bin inet_ntoa inet_aton inet6_ntoa inet6_aton st_x st_y st_astext st_asgeojson st_distance st_distance_sphere
        """))
    private static let sqlite = common.union(list("""
        total group_concat string_agg json_group_array json_group_object ifnull iif if trunc log2 random octet_length instr printf format hex unhex quote unicode
        typeof glob like soundex time datetime julianday unixepoch strftime timediff
        json json_extract json_type json_valid json_array json_object json_array_length json_quote json_each json_tree json_pretty json_set json_insert
        json_replace json_remove json_patch match bm25 highlight snippet sqlite_version generate_series
        pragma_table_info pragma_table_xinfo pragma_table_list pragma_foreign_key_list pragma_index_list pragma_index_info pragma_index_xinfo
        """))

    private static func list(_ text: String) -> Set<String> { Set(text.split(whereSeparator: \.isWhitespace).map(String.init)) }
}
