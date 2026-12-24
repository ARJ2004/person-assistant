import Foundation

/// Numbered steps. A step is never edited once it has been released: add a new one.
enum Schema {
    static let steps: [String] = [first, databases, speech, lookupSources]

    static func migrate(_ database: Database, backupFolder: URL?, steps: [String] = Schema.steps) throws {
        let current = try database.query("PRAGMA user_version").first?.int("user_version") ?? 0
        guard current <= steps.count else {
            throw AssistantError("This data was saved by a newer version of Personal Assistant. Update the app to open it.")
        }
        guard current < steps.count else { return }
        if current > 0, let backupFolder {
            try database.backUp(to: backupFolder.appendingPathComponent("before-version-\(steps.count).sqlite"))
        }
        for index in current..<steps.count {
            try database.write {
                try database.script(steps[index])
                try database.script("PRAGMA user_version = \(index + 1)")
            }
        }
    }

    /// Version 0.2.0. Which database a look-up was asked of, and whether the way to it is encrypted.
    private static let lookupSources = """
    ALTER TABLE lookup ADD COLUMN source TEXT;
    ALTER TABLE project_database ADD COLUMN is_encrypted INTEGER;
    """

    /// Version 0.2.0. Corrections of a meeting's text, the words a project expects in calls, and the new speech model for those
    /// who never picked another one than the old default.
    private static let speech = """
    ALTER TABLE segment ADD COLUMN other_text TEXT;
    ALTER TABLE segment ADD COLUMN heard_text TEXT;
    ALTER TABLE segment ADD COLUMN fix TEXT;
    ALTER TABLE segment ADD COLUMN unclear TEXT;
    ALTER TABLE project ADD COLUMN speech_words_json TEXT NOT NULL DEFAULT '[]';
    ALTER TABLE meeting ADD COLUMN text_setup_json TEXT;
    ALTER TABLE meeting ADD COLUMN text_again_json TEXT;
    ALTER TABLE meeting ADD COLUMN correction_json TEXT;
    UPDATE setting SET value_json = json_set(value_json, '$.speechModelID', 'best', '$.speechModelBefore', 'hinglish')
      WHERE key = 'app' AND json_valid(value_json) AND COALESCE(json_extract(value_json, '$.speechModelID'), 'hinglish') = 'hinglish';
    """

    /// Version 0.2.0. What's safe to show about a project's database, and every look-up with its rows.
    private static let databases = """
    CREATE TABLE project_database (
      project_id TEXT PRIMARY KEY REFERENCES project(id) ON DELETE CASCADE,
      kind TEXT CHECK (kind IN ('postgres','mysql','sqlite')),
      host TEXT,
      port INTEGER,
      database_name TEXT,
      user_name TEXT,
      ssh_host TEXT,
      hidden_json TEXT NOT NULL DEFAULT '[]',
      can_write INTEGER,
      tested_at INTEGER,
      problem TEXT,
      guesses_json TEXT,
      guessed_at INTEGER,
      asked_at INTEGER,
      declined_at INTEGER
    );
    CREATE TABLE lookup (
      id TEXT PRIMARY KEY,
      label TEXT NOT NULL,
      project_id TEXT NOT NULL REFERENCES project(id) ON DELETE CASCADE,
      request_id TEXT REFERENCES request(id) ON DELETE CASCADE,
      chat_id TEXT REFERENCES chat(id) ON DELETE CASCADE,
      run_id TEXT REFERENCES run(id) ON DELETE SET NULL,
      stage TEXT NOT NULL,
      sql_text TEXT NOT NULL,
      why TEXT NOT NULL,
      state TEXT NOT NULL CHECK (state IN ('waiting','done','failed','refused')),
      columns_json TEXT NOT NULL DEFAULT '[]',
      rows_json TEXT NOT NULL DEFAULT '[]',
      is_cut INTEGER NOT NULL DEFAULT 0,
      hidden_json TEXT NOT NULL DEFAULT '[]',
      problem TEXT,
      seconds REAL NOT NULL DEFAULT 0,
      created_at INTEGER NOT NULL,
      ran_at INTEGER,
      CHECK ((request_id IS NULL) <> (chat_id IS NULL))
    );
    CREATE UNIQUE INDEX lookup_of_request ON lookup(request_id, label) WHERE request_id IS NOT NULL;
    CREATE UNIQUE INDEX lookup_of_chat ON lookup(chat_id, label) WHERE chat_id IS NOT NULL;
    CREATE INDEX lookup_of_run ON lookup(run_id);
    """

    // Times are Unix milliseconds. Columns that end in _json hold a Codable value.
    private static let first = """
    CREATE TABLE project (
      id TEXT PRIMARY KEY,
      name TEXT NOT NULL,
      words TEXT NOT NULL DEFAULT '',
      engine TEXT CHECK (engine IN ('claude_code','codex')),
      guide_path TEXT,
      reply_language TEXT NOT NULL DEFAULT 'english',
      skip_brief_for_questions INTEGER NOT NULL DEFAULT 1,
      editor TEXT,
      blocked_json TEXT NOT NULL DEFAULT '[]',
      checks_json TEXT NOT NULL DEFAULT '[]',
      archived_at INTEGER,
      created_at INTEGER NOT NULL
    );
    CREATE TABLE project_folder (
      id TEXT PRIMARY KEY,
      project_id TEXT NOT NULL REFERENCES project(id) ON DELETE CASCADE,
      path TEXT NOT NULL,
      is_primary INTEGER NOT NULL DEFAULT 0,
      UNIQUE (project_id, path)
    );
    CREATE UNIQUE INDEX one_primary_folder ON project_folder(project_id) WHERE is_primary = 1;

    CREATE TABLE request (
      id TEXT PRIMARY KEY,
      project_id TEXT REFERENCES project(id) ON DELETE RESTRICT,
      title TEXT NOT NULL DEFAULT '',
      type TEXT CHECK (type IN ('data_change','new_feature','bug','question')),
      state TEXT NOT NULL DEFAULT 'draft' CHECK (state IN
        ('draft','preparing','needs_answers','investigating','report_ready','approved',
         'changing','change_ready','done','declined','stuck','cancelled')),
      resume_state TEXT,
      sender TEXT NOT NULL DEFAULT '',
      channel TEXT NOT NULL DEFAULT '',
      received_at INTEGER,
      context_json TEXT,
      created_at INTEGER NOT NULL,
      updated_at INTEGER NOT NULL,
      deleting_at INTEGER,
      CHECK (project_id IS NOT NULL OR state IN ('draft','cancelled'))
    );
    CREATE INDEX request_list ON request(state, updated_at DESC);
    CREATE INDEX request_by_project ON request(project_id, updated_at DESC);

    CREATE TABLE source (
      id TEXT PRIMARY KEY,
      kind TEXT NOT NULL CHECK (kind IN ('text','image','table','audio','transcript')),
      original_name TEXT,
      text TEXT,
      relative_path TEXT,
      readable_path TEXT,
      sha256 TEXT NOT NULL,
      detail TEXT NOT NULL DEFAULT '',
      created_at INTEGER NOT NULL
    );
    CREATE TABLE request_source (
      request_id TEXT NOT NULL REFERENCES request(id) ON DELETE CASCADE,
      source_id TEXT NOT NULL REFERENCES source(id) ON DELETE CASCADE,
      position INTEGER NOT NULL,
      PRIMARY KEY (request_id, source_id)
    );

    CREATE TABLE chat (
      id TEXT PRIMARY KEY,
      project_id TEXT NOT NULL REFERENCES project(id) ON DELETE CASCADE,
      request_id TEXT REFERENCES request(id) ON DELETE CASCADE,
      title TEXT NOT NULL,
      created_at INTEGER NOT NULL,
      updated_at INTEGER NOT NULL
    );
    CREATE TABLE chat_message (
      id TEXT PRIMARY KEY,
      chat_id TEXT NOT NULL REFERENCES chat(id) ON DELETE CASCADE,
      author TEXT NOT NULL CHECK (author IN ('user','assistant','problem')),
      text TEXT NOT NULL,
      run_id TEXT,
      created_at INTEGER NOT NULL
    );
    CREATE INDEX chat_messages ON chat_message(chat_id, created_at);

    CREATE TABLE meeting (
      id TEXT PRIMARY KEY,
      title TEXT NOT NULL,
      app_name TEXT NOT NULL DEFAULT '',
      state TEXT NOT NULL,
      audio_folder TEXT,
      duration REAL NOT NULL DEFAULT 0,
      problem TEXT,
      started_at INTEGER NOT NULL,
      ended_at INTEGER
    );
    CREATE TABLE meeting_project (
      meeting_id TEXT NOT NULL REFERENCES meeting(id) ON DELETE CASCADE,
      project_id TEXT NOT NULL REFERENCES project(id) ON DELETE CASCADE,
      position INTEGER NOT NULL,
      PRIMARY KEY (meeting_id, project_id)
    );
    CREATE TABLE segment (
      id TEXT PRIMARY KEY,
      meeting_id TEXT NOT NULL REFERENCES meeting(id) ON DELETE CASCADE,
      starts REAL NOT NULL,
      ends REAL NOT NULL,
      speaker TEXT NOT NULL,
      text TEXT NOT NULL,
      project_id TEXT REFERENCES project(id) ON DELETE SET NULL,
      confirmed INTEGER NOT NULL DEFAULT 0
    );
    CREATE INDEX segments ON segment(meeting_id, starts);
    CREATE TABLE heard_request (
      id TEXT PRIMARY KEY,
      meeting_id TEXT NOT NULL REFERENCES meeting(id) ON DELETE CASCADE,
      project_id TEXT NOT NULL REFERENCES project(id) ON DELETE CASCADE,
      title TEXT NOT NULL,
      summary TEXT NOT NULL,
      quote TEXT NOT NULL,
      speaker TEXT NOT NULL,
      starts REAL NOT NULL,
      state TEXT NOT NULL DEFAULT 'open',
      request_id TEXT REFERENCES request(id) ON DELETE SET NULL
    );

    CREATE TABLE engine_session (
      id TEXT PRIMARY KEY,
      owner_id TEXT NOT NULL,
      engine TEXT NOT NULL,
      external_id TEXT NOT NULL,
      purpose TEXT NOT NULL,
      cwd TEXT NOT NULL,
      replaces_id TEXT REFERENCES engine_session(id) ON DELETE SET NULL,
      created_at INTEGER NOT NULL,
      UNIQUE (engine, external_id)
    );
    CREATE INDEX sessions_of ON engine_session(owner_id, purpose, created_at DESC);

    CREATE TABLE run (
      id TEXT PRIMARY KEY,
      request_id TEXT REFERENCES request(id) ON DELETE CASCADE,
      chat_id TEXT REFERENCES chat(id) ON DELETE CASCADE,
      meeting_id TEXT REFERENCES meeting(id) ON DELETE CASCADE,
      project_id TEXT REFERENCES project(id) ON DELETE CASCADE,
      session_id TEXT REFERENCES engine_session(id) ON DELETE SET NULL,
      engine TEXT NOT NULL,
      stage TEXT NOT NULL,
      attempt INTEGER NOT NULL DEFAULT 1,
      state TEXT NOT NULL DEFAULT 'queued' CHECK (state IN
        ('queued','starting','running','stopping','succeeded','failed','cancelled','interrupted')),
      priority INTEGER NOT NULL DEFAULT 0,
      spec_json TEXT NOT NULL,
      result TEXT,
      failure_json TEXT,
      pid INTEGER,
      pid_started_at INTEGER,
      engine_version TEXT,
      code_state TEXT,
      queued_at INTEGER NOT NULL,
      started_at INTEGER,
      ended_at INTEGER
    );
    CREATE UNIQUE INDEX one_live_run_per_session ON run(session_id)
      WHERE state IN ('starting','running','stopping');
    CREATE UNIQUE INDEX one_open_run_per_request ON run(request_id)
      WHERE state IN ('queued','starting','running','stopping');
    CREATE UNIQUE INDEX one_open_run_per_chat ON run(chat_id)
      WHERE state IN ('queued','starting','running','stopping');
    CREATE INDEX run_queue ON run(priority DESC, queued_at) WHERE state = 'queued';

    CREATE TABLE attention_item (
      id TEXT PRIMARY KEY,
      request_id TEXT REFERENCES request(id) ON DELETE CASCADE,
      meeting_id TEXT REFERENCES meeting(id) ON DELETE CASCADE,
      project_id TEXT REFERENCES project(id) ON DELETE CASCADE,
      run_id TEXT REFERENCES run(id) ON DELETE SET NULL,
      kind TEXT NOT NULL,
      need TEXT NOT NULL,
      why TEXT NOT NULL,
      blocks_work INTEGER NOT NULL,
      payload_json TEXT NOT NULL DEFAULT '{}',
      dedupe_key TEXT NOT NULL,
      state TEXT NOT NULL DEFAULT 'open' CHECK (state IN ('open','resolved','withdrawn')),
      created_at INTEGER NOT NULL,
      notified_at INTEGER,
      resolved_at INTEGER
    );
    CREATE UNIQUE INDEX one_open_item ON attention_item(dedupe_key) WHERE state = 'open';

    CREATE TABLE question (
      id TEXT PRIMARY KEY,
      item_id TEXT NOT NULL REFERENCES attention_item(id) ON DELETE CASCADE,
      request_id TEXT NOT NULL REFERENCES request(id) ON DELETE CASCADE,
      number INTEGER NOT NULL CHECK (number BETWEEN 1 AND 3),
      text TEXT NOT NULL,
      depends TEXT NOT NULL,
      choices_json TEXT NOT NULL,
      suggestion TEXT NOT NULL,
      answer_kind TEXT CHECK (answer_kind IN ('choice','typed','you_decide')),
      answer TEXT,
      answered_at INTEGER,
      UNIQUE (request_id, number)
    );

    CREATE TABLE brief (
      id TEXT PRIMARY KEY,
      request_id TEXT NOT NULL REFERENCES request(id) ON DELETE CASCADE,
      version INTEGER NOT NULL,
      by_user INTEGER NOT NULL,
      body_json TEXT NOT NULL,
      accepted_at INTEGER,
      created_at INTEGER NOT NULL,
      UNIQUE (request_id, version)
    );
    CREATE TABLE report (
      id TEXT PRIMARY KEY,
      request_id TEXT NOT NULL REFERENCES request(id) ON DELETE CASCADE,
      brief_id TEXT NOT NULL REFERENCES brief(id) ON DELETE CASCADE,
      version INTEGER NOT NULL,
      body_json TEXT NOT NULL,
      sha256 TEXT NOT NULL,
      code_state TEXT,
      checked_at INTEGER,
      created_at INTEGER NOT NULL,
      UNIQUE (request_id, version)
    );
    CREATE TABLE claim (
      id TEXT PRIMARY KEY,
      report_id TEXT NOT NULL REFERENCES report(id) ON DELETE CASCADE,
      key TEXT NOT NULL,
      text TEXT NOT NULL,
      status TEXT NOT NULL CHECK (status IN ('found','guess','not_found')),
      verdict TEXT NOT NULL DEFAULT 'unchecked' CHECK (verdict IN ('unchecked','confirmed','not_confirmed')),
      note TEXT NOT NULL DEFAULT '',
      evidence_json TEXT NOT NULL DEFAULT '[]',
      position INTEGER NOT NULL,
      UNIQUE (report_id, key)
    );
    CREATE TABLE decision (
      id TEXT PRIMARY KEY,
      request_id TEXT NOT NULL REFERENCES request(id) ON DELETE CASCADE,
      report_id TEXT REFERENCES report(id) ON DELETE CASCADE,
      kind TEXT NOT NULL,
      option INTEGER,
      note TEXT NOT NULL DEFAULT '',
      shown_sha256 TEXT NOT NULL DEFAULT '',
      created_at INTEGER NOT NULL
    );
    CREATE TABLE follow_up (
      id TEXT PRIMARY KEY,
      request_id TEXT NOT NULL REFERENCES request(id) ON DELETE CASCADE,
      question TEXT NOT NULL,
      answer TEXT,
      created_at INTEGER NOT NULL,
      answered_at INTEGER
    );
    CREATE TABLE event (
      id INTEGER PRIMARY KEY AUTOINCREMENT,
      request_id TEXT NOT NULL REFERENCES request(id) ON DELETE CASCADE,
      kind TEXT NOT NULL,
      detail TEXT NOT NULL DEFAULT '',
      created_at INTEGER NOT NULL
    );

    CREATE TABLE code_change (
      id TEXT PRIMARY KEY,
      request_id TEXT NOT NULL REFERENCES request(id) ON DELETE CASCADE,
      folder TEXT NOT NULL,
      branch TEXT NOT NULL,
      worktree TEXT NOT NULL,
      base_commit TEXT NOT NULL,
      state TEXT NOT NULL,
      summary_json TEXT,
      checks_json TEXT NOT NULL DEFAULT '[]',
      pull_request_url TEXT,
      created_at INTEGER NOT NULL,
      updated_at INTEGER NOT NULL
    );
    CREATE TABLE command_approval (
      id TEXT PRIMARY KEY,
      change_id TEXT NOT NULL REFERENCES code_change(id) ON DELETE CASCADE,
      command TEXT NOT NULL,
      sha256 TEXT NOT NULL,
      allowed INTEGER NOT NULL,
      created_at INTEGER NOT NULL
    );

    CREATE TABLE project_skill (
      id TEXT PRIMARY KEY,
      project_id TEXT NOT NULL REFERENCES project(id) ON DELETE CASCADE,
      name TEXT NOT NULL,
      stages_json TEXT NOT NULL,
      body TEXT NOT NULL,
      is_on INTEGER NOT NULL DEFAULT 1,
      UNIQUE (project_id, name)
    );
    CREATE TABLE score_case (
      id TEXT PRIMARY KEY,
      project_id TEXT NOT NULL REFERENCES project(id) ON DELETE CASCADE,
      title TEXT NOT NULL,
      message TEXT NOT NULL,
      expected_json TEXT NOT NULL,
      created_at INTEGER NOT NULL
    );
    CREATE TABLE score_result (
      id TEXT PRIMARY KEY,
      case_id TEXT NOT NULL REFERENCES score_case(id) ON DELETE CASCADE,
      setup TEXT NOT NULL,
      found_json TEXT NOT NULL,
      score REAL NOT NULL,
      created_at INTEGER NOT NULL
    );

    CREATE TABLE setting (key TEXT PRIMARY KEY, value_json TEXT NOT NULL);

    CREATE VIRTUAL TABLE request_search USING fts5(
      request_id UNINDEXED, project_id UNINDEXED, title, words, answers, report,
      tokenize = "unicode61 categories 'L* N* Co M*'"
    );
    CREATE VIRTUAL TABLE segment_search USING fts5(
      segment_id UNINDEXED, meeting_id UNINDEXED, text,
      tokenize = "unicode61 categories 'L* N* Co M*'"
    );
    -- Without this, the words of a deleted request stay in the index until it's next rebuilt.
    INSERT INTO request_search (request_search, rank) VALUES ('secure-delete', 1);
    INSERT INTO segment_search (segment_search, rank) VALUES ('secure-delete', 1);
    """
}
