;; graph-store.ss
;; The graph memory, in its own SQLite file. It is the agent's only memory:
;; it replaced a memory store, a knowledge base and a saved conversation.
;;
;; Every step the agent takes is a node: an input, a reasoning block, a
;; tool call, a tool result, a reply or a note. A step never changes
;; except for its description. There is no session column; every
;; conversation sits in the same tables, joined by one `follows` chain
;; that this library writes itself, so recency needs no session.
;;
;; A tool call and its result carry the tool's name as their source. The
;; label a model sees is built from it (graph-node-label), so the user's
;; words, which are instructions, never look like a page a tool fetched.
;;
;; Search reads only a node's description, and where that is the JSON of a
;; call or a result, the text without its escapes. A body of at most
;; graph-description-limit characters is its own description. A longer
;; body gets its first graph-description-limit characters as a stand-in
;; and is listed by graph-store-pending until the agent's model writes a
;; real description (graph-describe.ss).
;;
;; A summary is the one other kind of node. graph-store-set-groups!
;; writes one per group of related steps, joined to each member by a
;; summarises edge; its description is an index of what the group holds.
;; It is derived from the steps, so unlike them it may be rewritten or
;; deleted. It is searchable, and nothing else here sees it: it is not in
;; the follows chain, the newest nodes, the pending nodes or a spread.
;;
;; A procedure is the last kind: Scheme code that the agent wrote and the
;; checker accepted, kept to be loaded again (procedures.ss splits it from
;; its program). It is no step, so like a summary it is outside all that is
;; said of steps here, and it has no edge but one from a note that corrects
;; it. Only a search for the kind procedure finds it. Its source says what
;; is known of it: graded, when a grader found the program right, or ran.
;; The procedure table holds its name and whether it is the current one of
;; that name; the others are hidden as revised notes are.
;;
;; Every step is in one group, kept in step_group under a node id that
;; names it. graph-store-set-groups! writes them all: a group with a
;; summary has the summary's id, a smaller one its first step's. A step
;; written since is a group of its own until graph-store-place! or
;; graph-store-stay! moves it.
;;
;; Summaries are written in passes, which may be rarer than splits. A pass
;; is the list of summaries that waited when it began, less those written
;; since, and it is kept in the file because a process may end in the
;; middle of one.
;;
;; Edges carry a weight, which time never changes. Adding an edge that
;; exists adds to it, and dates the edge by the later of the two times. A
;; follows edge, which says no more than that one step came after another,
;; weighs less the longer the time between the two steps; that is settled
;; when the later one is written. Of two edges of similar weight, a spread
;; prefers the newer.

(library (scheme-agent graph-store)
  (export make-graph-store
          graph-store?
          graph-store-db
          graph-store-add-node!
          graph-store-set-description!
          graph-store-get
          graph-store-count
          graph-store-newest
          graph-store-pending
          graph-store-add-edge!
          graph-store-edge-weight
          graph-store-search
          graph-words-sql
          graph-store-spread
          graph-store-set-groups!
          graph-store-summaries
          graph-store-members
          graph-store-grouping-edges
          graph-store-group
          graph-store-current-group
          graph-store-cover-group!
          graph-store-place!
          graph-store-stay!
          graph-store-unwritten
          graph-store-unsplit-count
          graph-store-begin-pass!
          graph-store-steps-since-pass
          graph-store-pass-waiting
          graph-store-revised-ids
          graph-store-revisers
          graph-store-add-procedure!
          graph-store-procedures
          graph-store-corrected-procedures
          graph-store-procedure-name
          graph-node?
          graph-node-id
          graph-node-kind
          graph-node-body
          graph-node-description
          graph-node-at
          graph-node-pending?
          graph-node-source
          graph-node-label
          graph-node-kinds
          graph-edge-kinds
          graph-description-limit
          graph-spread-fanout)
  (import (chezscheme)
          (scheme-agent sqlite)
          (scheme-agent fts)
          (scheme-agent louvain)
          (scheme-agent util)
          (only (chaos json) json-write))

  (define-record-type graph (fields path db))
  (define (graph-store? x) (graph? x))
  (define (graph-store-db g) (graph-db g))

  (define-record-type graph-node
    (fields id kind body description at pending? source))

  (define graph-node-kinds
    '("input" "reasoning" "tool_call" "tool_result" "reply" "note"))
  (define graph-edge-kinds
    '("follows" "triggered_by" "result_of" "related" "recalled" "revises"))

  ;; Both the most characters a description may hold and the size above
  ;; which one is generated.
  (define graph-description-limit 1000)
  ;; The seconds between two steps at which their follows edge weighs half.
  (define follows-half-gap 3600)
  ;; Spreading follows at most this many of a node's strongest edges.
  (define graph-spread-fanout 5)

  ;; -------------------------------------------------------------------------
  ;; Schema
  ;; -------------------------------------------------------------------------

  ;; The node table under this name.
  (define (node-table name)
    (string-append "
    CREATE TABLE " name " (
      node_id     INTEGER PRIMARY KEY AUTOINCREMENT,
      kind        TEXT NOT NULL CHECK (kind IN
                    ('input','reasoning','tool_call','tool_result','reply','note','summary',
                     'procedure')),
      body        TEXT NOT NULL,
      description TEXT NOT NULL,
      pending     INTEGER NOT NULL CHECK (pending IN (0, 1)),
      at          INTEGER NOT NULL,
      source      TEXT);"))

  ;; It and the edge table. An upgrade builds the new ones beside the old.
  (define (tables node edge)
    (string-append (node-table node) "
    CREATE TABLE " edge " (
      src         INTEGER NOT NULL REFERENCES node(node_id),
      dst         INTEGER NOT NULL REFERENCES node(node_id),
      kind        TEXT NOT NULL CHECK (kind IN
                    ('follows','triggered_by','result_of','related','recalled','revises',
                     'summarises')),
      weight      REAL NOT NULL CHECK (weight > 0),
      at          INTEGER NOT NULL,
      PRIMARY KEY (src, dst, kind),
      CHECK (src <> dst));"))

  ;; What hangs off those tables. split holds one row, the greatest node id
  ;; when the graph was last split into groups.
  (define indexes "
    CREATE INDEX edge_dst ON edge(dst);
    CREATE TABLE split (node_id INTEGER NOT NULL);
    INSERT INTO split VALUES (0);
    PRAGMA user_version = 3;")

  (define schema
    (string-append (tables "node" "edge") indexes))

  ;; Brings a graph file from before summaries to this schema. SQLite can
  ;; not alter a CHECK, so the tables are copied; dropping the old ones
  ;; takes their triggers and index along.
  (define upgrade
    (string-append (tables "node_new" "edge_new")
                   "INSERT INTO node_new (node_id, kind, body, description, pending, at)
                      SELECT node_id, kind, body, description, pending, at FROM node;
                    INSERT INTO edge_new SELECT src, dst, kind, weight, at FROM edge;
                    DROP TABLE edge;
                    DROP TABLE node;
                    ALTER TABLE node_new RENAME TO node;
                    ALTER TABLE edge_new RENAME TO edge;"
                   indexes))

  ;; Brings a graph file from before sources to this schema. Its steps keep
  ;; no source.
  (define add-source "ALTER TABLE node ADD COLUMN source TEXT; PRAGMA user_version = 3;")

  ;; The group of each step. A file from before it gets the groups of its
  ;; summaries.
  (define add-step-groups "
    CREATE TABLE step_group (
      node_id INTEGER PRIMARY KEY REFERENCES node(node_id),
      grp     INTEGER NOT NULL);
    CREATE INDEX step_group_grp ON step_group(grp);
    PRAGMA user_version = 4;")

  ;; pass holds one row, the greatest node id when the last summary pass
  ;; began, and pass_summary the summaries it has still to write. In a file
  ;; from before them every split began a pass.
  (define add-pass "
    CREATE TABLE pass (node_id INTEGER NOT NULL);
    INSERT INTO pass SELECT node_id FROM split;
    CREATE TABLE pass_summary (node_id INTEGER PRIMARY KEY REFERENCES node(node_id) ON DELETE CASCADE);
    INSERT INTO pass_summary SELECT node_id FROM node WHERE kind = 'summary' AND pending = 1;
    PRAGMA user_version = 5;")

  ;; Lets a node be a procedure. The node table is copied, for its CHECK, and
  ;; the copy goes on counting ids where the old one was, so the id of a
  ;; summary deleted since is not given out again.
  (define add-procedures
    (string-append (node-table "node_new") "
    INSERT INTO node_new (node_id, kind, body, description, pending, at, source)
      SELECT node_id, kind, body, description, pending, at, source FROM node;
    DELETE FROM sqlite_sequence WHERE name = 'node_new';
    INSERT INTO sqlite_sequence SELECT 'node_new', seq FROM sqlite_sequence WHERE name = 'node';
    DROP TABLE node;
    ALTER TABLE node_new RENAME TO node;
    CREATE TABLE procedure (
      node_id INTEGER PRIMARY KEY REFERENCES node(node_id),
      name    TEXT NOT NULL,
      current INTEGER NOT NULL CHECK (current IN (0, 1)));
    CREATE INDEX procedure_name ON procedure(name);
    CREATE UNIQUE INDEX procedure_current ON procedure(name) WHERE current = 1;
    PRAGMA user_version = 7;"))

  ;; SQL for the text of a node's description, its columns named with this
  ;; prefix. A call, and what these two tools return, are JSON, where a line
  ;; break is \n: read as it is, the index would hold a word that starts a
  ;; line as nword. So each escape becomes a space, the backslash's own
  ;; first, or its second half would start another. What the model wrote of a
  ;; step is no part of its body, and an error is no JSON object.
  (define (graph-words-sql prefix)
    (define (col name) (string-append prefix name))
    (string-append
      "CASE WHEN substr(" (col "body") ", 1, length(" (col "description") ")) = " (col "description") "
              AND (" (col "kind") " = 'tool_call' OR
                   (" (col "source") " IN ('execute_scheme_code', 'rest_api_call')
                    AND substr(" (col "body") ", 1, 1) = '{'))
            THEN "
      (fold-left (lambda (sql c) (string-append "replace(" sql ", '" (json-escape c) "', ' ')"))
                 (col "description")
                 (cons #\\ (map integer->char (iota 32))))
      " ELSE " (col "description") " END"))

  ;; c as json-write spells it inside a string.
  (define (json-escape c)
    (let ((s (call-with-string-output-port (lambda (p) (json-write (string c) p)))))
      (substring s 1 (- (string-length s) 1))))

  ;; The search index and the triggers that keep it in step with the node
  ;; table. It keeps no copy of the text, so to take a description out it
  ;; must be given again as it was put in. A file from before it held the
  ;; descriptions as they are, escapes and all.
  (define index-words
    (let ((put (string-append "INSERT INTO node_fts(rowid, description) VALUES (new.node_id, "
                              (graph-words-sql "new.") ");"))
          (take (string-append "INSERT INTO node_fts(node_fts, rowid, description)
                                  VALUES ('delete', old.node_id, " (graph-words-sql "old.") ");")))
      (string-append "
    DROP TABLE IF EXISTS node_fts;
    DROP TRIGGER IF EXISTS node_ai;
    DROP TRIGGER IF EXISTS node_au;
    DROP TRIGGER IF EXISTS node_ad;
    CREATE VIRTUAL TABLE node_fts USING fts5(description, content='');
    INSERT INTO node_fts(rowid, description) SELECT node_id, " (graph-words-sql "") " FROM node;
    CREATE TRIGGER node_ai AFTER INSERT ON node BEGIN " put " END;
    CREATE TRIGGER node_au AFTER UPDATE OF description ON node BEGIN " take put " END;
    CREATE TRIGGER node_ad AFTER DELETE ON node BEGIN " take " END;
    PRAGMA user_version = 8;")))

  ;; What the edge between two steps recorded at these times weighs: 1 with
  ;; no gap, 0.5 at follows-half-gap, 0.18 at a day, 0.10 at 30 days. It
  ;; falls with the log of the gap, because steps of one run are seconds
  ;; apart and runs are hours or days apart, and it never reaches 0. An
  ;; importer may write a step dated before the last one, hence the abs.
  (define (follows-weight at1 at2)
    (/ 1.0 (+ 1.0 (log (+ 1.0 (/ (abs (- at2 at1)) follows-half-gap)) 2))))

  ;; Weighs the follows edges of a file from before they were weighed by
  ;; their gap, where each was written at 1.
  (define (weigh-follows! db)
    (for-each (lambda (r)
                (sqlite-run db "UPDATE edge SET weight = ? WHERE src = ? AND dst = ? AND kind = 'follows'"
                            (list (follows-weight (vector-ref r 2) (vector-ref r 3))
                                  (vector-ref r 0) (vector-ref r 1))))
              (sqlite-query db
                "SELECT e.src, e.dst, a.at, b.at FROM edge e
                   JOIN node a ON a.node_id = e.src
                   JOIN node b ON b.node_id = e.dst
                 WHERE e.kind = 'follows'" '()))
    (sqlite-exec db "PRAGMA user_version = 6"))

  ;; What a node must be to count as a step, in SQL.
  (define a-step "kind NOT IN ('summary', 'procedure')")

  ;; Writes the groups that summaries cover, then small, lists of steps
  ;; under their first, then every step in neither as its own.
  (define (write-step-groups! db small)
    (sqlite-exec db "DELETE FROM step_group;
                     INSERT INTO step_group SELECT dst, src FROM edge WHERE kind = 'summarises';")
    (for-each (lambda (grp)
                (for-each (lambda (m)
                            (sqlite-run db "INSERT INTO step_group VALUES (?, ?)" (list m (apply min grp))))
                          grp))
              small)
    (sqlite-exec db (string-append "INSERT INTO step_group SELECT node_id, node_id FROM node
                     WHERE " a-step " AND node_id NOT IN (SELECT node_id FROM step_group)")))

  (define (source-column? db)
    (pair? (sqlite-query db "SELECT 1 FROM pragma_table_info('node') WHERE name = 'source'" '())))

  (define (user-version db)
    (vector-ref (car (sqlite-query db "PRAGMA user_version" '())) 0))

  (define (table? db name)
    (pair? (sqlite-query db "SELECT 1 FROM sqlite_master WHERE type = 'table' AND name = ?"
                         (list name))))

  ;; A file of the stores before the graph is refused: a graph laid over it
  ;; would open empty and hide what the file holds.
  (define (make-graph-store path)
    (let ((db (sqlite-open path)))
      (guard (e (#t (sqlite-close db) (raise e)))
        (sqlite-exec db "PRAGMA journal_mode = WAL")
        ;; Off for the upgrade, which drops a table others refer to.
        (sqlite-exec db "PRAGMA foreign_keys = OFF")
        (cond
         ((not (table? db "node"))
          (when (or (table? db "memory") (table? db "entry"))
            (error 'make-graph-store
                   "a memory store or knowledge base, not a graph; import it with --memory or --kb"
                   path))
          (call-with-sqlite-transaction db
            (lambda () (sqlite-exec db schema))))
         ((not (table? db "split"))
          (call-with-sqlite-transaction db
            (lambda () (sqlite-exec db upgrade))))
         ((not (source-column? db))
          (call-with-sqlite-transaction db
            (lambda () (sqlite-exec db add-source)))))
        (unless (table? db "step_group")
          (call-with-sqlite-transaction db
            (lambda ()
              (sqlite-exec db add-step-groups)
              (write-step-groups! db '()))))
        (unless (table? db "pass")
          (call-with-sqlite-transaction db
            (lambda () (sqlite-exec db add-pass))))
        ;; No table tells this step apart. By here every file has a version
        ;; the steps above wrote.
        (when (< (user-version db) 6)
          (call-with-sqlite-transaction db
            (lambda () (weigh-follows! db))))
        (unless (table? db "procedure")
          (call-with-sqlite-transaction db
            (lambda () (sqlite-exec db add-procedures))))
        (when (< (user-version db) 8)
          (call-with-sqlite-transaction db
            (lambda () (sqlite-exec db index-words))))
        (sqlite-exec db "PRAGMA foreign_keys = ON")
        (make-graph path db))))

  (define (now) (time-second (current-time)))

  (define (blank? s)
    (let loop ((i 0))
      (or (= i (string-length s))
          (and (char-whitespace? (string-ref s i)) (loop (+ i 1))))))

  ;; -------------------------------------------------------------------------
  ;; Nodes
  ;; -------------------------------------------------------------------------

  (define columns "node_id, kind, body, description, at, pending, source")

  (define (row->node r)
    (make-graph-node (vector-ref r 0) (vector-ref r 1) (vector-ref r 2) (vector-ref r 3)
                     (vector-ref r 4) (= 1 (vector-ref r 5)) (vector-ref r 6)))

  ;; What a model is shown as the node's kind: "user" for the user's words,
  ;; "result <tool>" for any other tool result, or "result" when its tool is
  ;; not known, what is known of a procedure, and the kind itself for the rest. The user's words are an
  ;; input or what the ask_user tool returned.
  (define (graph-node-label n)
    (let ((kind (graph-node-kind n)) (source (graph-node-source n)))
      (cond ((string=? kind "input") "user")
            ((string=? kind "procedure")
             (if (equal? source "graded")
                 "procedure, graded correct"
                 "procedure, ran, not proven correct"))
            ((not (string=? kind "tool_result")) kind)
            ((not source) "result")
            ((string=? source "ask_user") "user")
            (else (string-append "result " (plain-name source))))))

  ;; A model can call a tool that does not exist, under any name. Only
  ;; letters, digits, - and _ are shown, so a name cannot pass for the end
  ;; of its entry's label and the start of another.
  (define (plain-name s)
    (list->string
     (map (lambda (c)
            (if (or (char<=? #\a c #\z) (char<=? #\A c #\Z) (char<=? #\0 c #\9) (char=? c #\-)) c #\_))
          (string->list s))))

  (define (graph-store-get g id)
    (let ((rows (sqlite-query (graph-db g)
                  (string-append "SELECT " columns " FROM node WHERE node_id = ?")
                  (list id))))
      (and (pair? rows) (row->node (car rows)))))

  (define (graph-store-count g)
    (vector-ref (car (sqlite-query (graph-db g) "SELECT count(*) FROM node" '())) 0))

  ;; Ids of the n newest nodes, newest first. Ids are AUTOINCREMENT and the
  ;; follows chain joins consecutive nodes, so id order is chain order.
  (define (graph-store-newest g n)
    ;; A negative LIMIT means no limit to SQLite, hence the max.
    (map (lambda (r) (vector-ref r 0))
         (sqlite-query (graph-db g)
           (string-append "SELECT node_id FROM node WHERE " a-step " ORDER BY node_id DESC LIMIT ?") (list (max n 0)))))

  ;; Ids of nodes still carrying a stand-in description, oldest first.
  (define (graph-store-pending g)
    (map (lambda (r) (vector-ref r 0))
         (sqlite-query (graph-db g)
           (string-append "SELECT node_id FROM node WHERE pending = 1 AND " a-step " ORDER BY node_id") '())))

  ;; Writes a node and its follows edge to the node before it, in one
  ;; transaction. An empty body is allowed (a tool may print nothing); its
  ;; node is then found by edges, not by search. at defaults to now, as does
  ;; #f; the importer passes the old time. source is the name of the tool of
  ;; a call or a result, #f when there is none.
  ;; Returns the new node's id.
  (define graph-store-add-node!
    (case-lambda
      ((g kind body) (graph-store-add-node! g kind body (now)))
      ((g kind body at) (graph-store-add-node! g kind body at #f))
      ((g kind body at source)
       (unless (member kind graph-node-kinds)
         (error 'graph-store-add-node! "unknown node kind" kind))
       ;; Anything else stored here would leave the next step without a
       ;; weight for its follows edge.
       (unless (or (not at) (and (real? at) (finite? at)))
         (error 'graph-store-add-node! "time must be a number of seconds" at))
       (let* ((long? (> (string-length body) graph-description-limit))
              (description (if long? (substring body 0 graph-description-limit) body))
              (at (or at (now)))
              (db (graph-db g)))
         (call-with-sqlite-transaction db
           (lambda ()
             ;; let*, not let: prev must be read before the insert.
             (let* ((prev (sqlite-query db
                            (string-append "SELECT node_id, at FROM node WHERE " a-step
                                           " ORDER BY node_id DESC LIMIT 1") '()))
                   (id (vector-ref
                        (car (sqlite-query db
                               "INSERT INTO node (kind, body, description, pending, at, source)
                                VALUES (?, ?, ?, ?, ?, ?) RETURNING node_id"
                               (list kind body description (if long? 1 0) at source)))
                        0)))
               (for-each (lambda (p)
                           (sqlite-run db
                             "INSERT INTO edge (src, dst, kind, weight, at) VALUES (?, ?, 'follows', ?, ?)"
                             (list id (vector-ref p 0) (follows-weight (vector-ref p 1) at) at)))
                         prev)
               (sqlite-run db "INSERT INTO step_group VALUES (?, ?)" (list id id))
               id)))))))

  (define (check-description who text)
    (cond ((blank? text) (error who "description must not be empty"))
          ((> (string-length text) graph-description-limit)
           (error who (format "description is ~a characters; the limit is ~a"
                              (string-length text) graph-description-limit)))))

  ;; Replaces a node's description and clears its pending flag. A summary
  ;; leaves the list of the pass, so that one pass writes it once. Returns
  ;; #f when no node has this id.
  (define (graph-store-set-description! g id text)
    (check-description 'graph-store-set-description! text)
    (call-with-sqlite-transaction (graph-db g)
      (lambda ()
        (sqlite-run (graph-db g) "DELETE FROM pass_summary WHERE node_id = ?" (list id))
        (pair? (sqlite-query (graph-db g)
                 "UPDATE node SET description = ?, pending = 0 WHERE node_id = ? RETURNING node_id"
                 (list text id))))))

  ;; -------------------------------------------------------------------------
  ;; Edges
  ;; -------------------------------------------------------------------------

  ;; Writes the edge src -> dst of this kind, or adds weight to the one
  ;; there, which then takes at as its time unless its own is later. A
  ;; revises edge also empties the summaries over the note it hides.
  (define graph-store-add-edge!
    (case-lambda
      ((g src dst kind weight) (graph-store-add-edge! g src dst kind weight (now)))
      ((g src dst kind weight at)
       (unless (member kind graph-edge-kinds)
         (error 'graph-store-add-edge! "unknown edge kind" kind))
       (unless (and (real? weight) (finite? weight) (> weight 0))
         (error 'graph-store-add-edge! "weight must be positive and finite" weight))
       (unless (real? at)
         (error 'graph-store-add-edge! "time must be a number of seconds" at))
       (let ((db (graph-db g)))
         (call-with-sqlite-transaction db
           (lambda ()
             (sqlite-run db
               "INSERT INTO edge (src, dst, kind, weight, at) VALUES (?, ?, ?, ?, ?)
                ON CONFLICT (src, dst, kind) DO UPDATE
                  SET weight = weight + excluded.weight, at = max(at, excluded.at)"
               (list src dst kind (inexact weight) at))
             (when (string=? kind "revises") (empty-summaries! db dst))))))))

  ;; Empties every summary that covers this note or the call that wrote it,
  ;; and leaves it to be written again: its text may tell what the note
  ;; said, and an empty summary is neither listed nor found. A summary that
  ;; already waits goes too, since the note may have left its group since.
  (define (empty-summaries! db note)
    (sqlite-run db
      "UPDATE node SET description = '', pending = 1
       WHERE kind = 'summary' AND
             (pending = 1 OR
              node_id IN (SELECT src FROM edge WHERE kind = 'summarises' AND
                            (dst = ?1 OR dst IN (SELECT dst FROM edge WHERE src = ?1 AND kind = 'result_of'))))"
      (list note)))

  ;; What the edge src -> dst of this kind weighs, or #f when there is no
  ;; such edge.
  (define (graph-store-edge-weight g src dst kind)
    (let ((rows (sqlite-query (graph-db g)
                  "SELECT weight FROM edge WHERE src = ? AND dst = ? AND kind = ?"
                  (list src dst kind))))
      (and (pair? rows) (vector-ref (car rows) 0))))

  ;; -------------------------------------------------------------------------
  ;; Search and spreading
  ;; -------------------------------------------------------------------------

  ;; Nodes whose description matches any word of text, best bm25 first,
  ;; at most k, as (id . score) pairs. bm25 is negative for a match, so
  ;; the score is its negation and higher is better. Given a kind, only
  ;; nodes of that kind are searched, and without one all but procedures;
  ;; the symbol step stands for every kind but summary and procedure, user for what the user typed: an input, or a
  ;; result of the ask_user tool, and topic for the steps that related
  ;; edges join: an input, any tool's result or a note.
  (define graph-store-search
    (case-lambda
      ((g text k) (graph-store-search g text k #f))
      ((g text k kind)
       (let ((q (fts-query text)))
         (if (not q)
             '()
             (map (lambda (r) (cons (vector-ref r 0) (- (vector-ref r 1))))
                  (sqlite-query (graph-db g)
                    (string-append
                      "SELECT node_fts.rowid, bm25(node_fts) FROM node_fts
                         JOIN node ON node.node_id = node_fts.rowid
                       WHERE node_fts MATCH ?1 AND (node.kind = ?2 OR (?2 = 'step' AND " a-step ")
                              OR (?2 = 'any' AND node.kind <> 'procedure')
                              OR (?2 = 'user' AND (node.kind = 'input' OR
                                    (node.kind = 'tool_result' AND node.source = 'ask_user')))
                              OR (?2 = 'topic' AND node.kind IN ('input', 'tool_result', 'note')))
                       ORDER BY bm25(node_fts), node_fts.rowid LIMIT ?3")
                    (list q (cond ((not kind) "any") ((symbol? kind) (symbol->string kind)) (else kind))
                          (max k 0)))))))))

  ;; The step of a weight on a scale where each step is 10% above the last.
  ;; Weights of one step count as similar. Steps, not a test of each pair,
  ;; because pairs within 10% do not chain into one order. A step is centred
  ;; on its power of 1.1, so a follows edge between steps up to two minutes
  ;; apart still counts as similar to an edge of weight 1.
  (define (weight-step w) (round (/ (log w) (log 1.1))))

  ;; An order on entries (id value . time): the higher (key value) first,
  ;; then the newer time, then the smaller id.
  (define (newer-first key)
    (lambda (a b)
      (let ((ka (key (cadr a))) (kb (key (cadr b)))
            (ta (cddr a)) (tb (cddr b)))
        (or (> ka kb)
            (and (= ka kb)
                 (or (> ta tb)
                     (and (= ta tb) (< (car a) (car b)))))))))

  ;; Of two (value . time), the one of higher value, or the newer when the
  ;; values are equal. nothing loses to any.
  (define nothing '(-inf.0 . -inf.0))
  (define (better a b)
    (if (or (> (car b) (car a))
            (and (= (car b) (car a)) (> (cdr b) (cdr a))))
        b
        a))

  ;; The graph-spread-fanout neighbours of id with the strongest edges, newer
  ;; edges first among similar weights, edges walked both ways, as
  ;; (neighbour weight . time). Two edges to one neighbour count once, at the
  ;; stronger weight and that edge's time, or the newer time when they weigh
  ;; the same. A neighbour for which (skip? neighbour) holds takes no place,
  ;; nor does a procedure.
  (define (strongest-neighbours g id skip?)
    (let ((best (make-eqv-hashtable)))
      (for-each (lambda (r)
                  (hashtable-update! best (vector-ref r 0)
                                     (lambda (old) (better old (cons (vector-ref r 1) (vector-ref r 2))))
                                     nothing))
                (sqlite-query (graph-db g)
                  "SELECT dst, weight, at FROM edge WHERE src = ? AND kind <> 'summarises'
                      AND dst NOT IN (SELECT node_id FROM procedure)
                   UNION ALL
                   SELECT src, weight, at FROM edge WHERE dst = ? AND kind <> 'summarises'"
                  (list id id)))
      (take-at-most
       (sort (newer-first weight-step)
             (filter (lambda (e) (not (skip? (car e)))) (hashtable-entries->alist best)))
       graph-spread-fanout)))

  ;; Spreads from seeds, a list of (id . score), at most hops edges out.
  ;; Crossing an edge that weighs w scales a score by w / (1 + w):
  ;; a unit edge halves it, and no edge lifts a node above the node it
  ;; was reached from, however often it was strengthened. A node reached
  ;; more than once keeps its best score. Returns (id . score) for the
  ;; seeds and every node reached, best first. Of nodes with one score,
  ;; a seed no other node raised comes first, then the node that got it over
  ;; the newer edge, then the smaller id.
  ;;
  ;; Each hop spreads the scores its frontier held when the hop began,
  ;; so a node raised during a hop waits for the next one. Reading the
  ;; live table instead let a raised node spread a hop too far, and made
  ;; the result depend on seed order. A neighbour that held at least the
  ;; spreading node's score when the hop began takes no fanout place: no
  ;; offer through an edge could raise it. That test reads the same
  ;; hop-start copy, so the order of nodes within a hop decides nothing.
  ;; Seed scores are expected positive, as search scores are; a negative
  ;; seed would rise as it spreads.
  (define (graph-store-spread g seeds hops)
    ;; What each node holds: its score and the time of the edge that gave
    ;; it. A seed needs no edge.
    (let ((held (make-eqv-hashtable)))
      (define (offer! id new)
        (let ((old (hashtable-ref held id nothing)))
          (hashtable-set! held id (better old new))
          (> (car new) (car old))))
      (for-each (lambda (p) (offer! (car p) (cons (cdr p) +inf.0))) seeds)
      (let loop ((frontier (vector->list (hashtable-keys held))) (hop 0))
        (unless (or (null? frontier) (>= hop hops))
          ;; Scores as the hop begins. Both the scores spread and the
          ;; skip test read this copy, never the table the hop writes.
          (let* ((before (hashtable-copy held))
                 (next (make-eqv-hashtable)))
            (define (score id) (car (hashtable-ref before id nothing)))
            (for-each
             (lambda (id)
               (let ((s (score id)))
                 (for-each (lambda (nw)
                             (let ((w (cadr nw)))
                               (when (offer! (car nw) (cons (* s (/ w (+ 1.0 w))) (cddr nw)))
                                 (hashtable-set! next (car nw) #t))))
                           (strongest-neighbours g id (lambda (n) (>= (score n) s))))))
             frontier)
            (loop (vector->list (hashtable-keys next)) (+ hop 1)))))
      (map (lambda (e) (cons (car e) (cadr e)))
           (sort (newer-first values) (hashtable-entries->alist held)))))

  ;; Ids of the nodes a revision hides: every note or procedure some later
  ;; note revises, each tool call such a note is result_of, and each
  ;; procedure another of its name replaced. The call holds the note's text
  ;; in its input, so hiding only the note would leave the old text in
  ;; context and search.
  (define (graph-store-revised-ids g)
    (map (lambda (r) (vector-ref r 0))
         (sqlite-query (graph-db g)
           "SELECT dst FROM edge WHERE kind = 'revises'
            UNION
            SELECT node_id FROM procedure WHERE current = 0
            UNION
            SELECT c.dst FROM edge r
              JOIN edge c ON c.src = r.dst AND c.kind = 'result_of'
              JOIN node n ON n.node_id = c.dst AND n.kind = 'tool_call'
            WHERE r.kind = 'revises'" '())))

  ;; Ids of the notes that revise id, and of those that revise them, and so on.
  (define (graph-store-revisers g id)
    (map (lambda (r) (vector-ref r 0))
         (sqlite-query (graph-db g)
           "WITH RECURSIVE later(id) AS (
              SELECT src FROM edge WHERE dst = ? AND kind = 'revises'
              UNION SELECT src FROM edge JOIN later ON dst = later.id WHERE kind = 'revises')
            SELECT id FROM later ORDER BY id" (list id))))

  ;; -------------------------------------------------------------------------
  ;; Procedures
  ;; -------------------------------------------------------------------------

  ;; Ids of the procedures that are the current ones of their name and that no
  ;; note corrects, oldest first.
  (define (graph-store-procedures g)
    (ids g "SELECT node_id FROM procedure WHERE current = 1 AND NOT EXISTS
              (SELECT 1 FROM edge WHERE dst = procedure.node_id AND kind = 'revises') ORDER BY node_id"))

  ;; Ids of those a note corrects, current or not, oldest first.
  (define (graph-store-corrected-procedures g)
    (ids g "SELECT node_id FROM procedure WHERE EXISTS
              (SELECT 1 FROM edge WHERE dst = procedure.node_id AND kind = 'revises') ORDER BY node_id"))

  (define (graph-store-procedure-name g id)
    (car (ids g "SELECT name FROM procedure WHERE node_id = ?" id)))

  (define (corrected? g id)
    (pair? (ids g "SELECT src FROM edge WHERE dst = ? AND kind = 'revises'" id)))

  ;; Keeps the code of the procedure name, with all it needs to run, as the
  ;; current one of that name. Code already kept under the name, compared as
  ;; data so that spaces and comments do not count, is not written again: its
  ;; node is current once more, and is graded if it is so now. Returns the
  ;; node's id, or #f, changing nothing, when a note corrects that very code.
  (define graph-store-add-procedure!
    (case-lambda
      ((g name code description graded?)
       (graph-store-add-procedure! g name code description graded? (now)))
      ((g name code description graded? at)
       (check-description 'graph-store-add-procedure! description)
       (let* ((db (graph-db g))
              (data (read-all-data code))
              (source (if graded? "graded" "ran")))
         (call-with-sqlite-transaction db
           (lambda ()
             (let ((same (find (lambda (id) (equal? data (read-all-data (graph-node-body (graph-store-get g id)))))
                               (ids g "SELECT node_id FROM procedure WHERE name = ? ORDER BY node_id" name))))
               (cond
                 ((and same (corrected? g same)) #f)
                 (else
                  (sqlite-run db "UPDATE procedure SET current = 0 WHERE name = ?" (list name))
                  (cond
                    (same
                     (sqlite-run db "UPDATE procedure SET current = 1 WHERE node_id = ?" (list same))
                     (when graded?
                       (sqlite-run db "UPDATE node SET source = 'graded' WHERE node_id = ?" (list same)))
                     same)
                    (else
                     (let ((id (car (ids g "INSERT INTO node (kind, body, description, pending, at, source)
                                            VALUES ('procedure', ?, ?, 0, ?, ?) RETURNING node_id"
                                         code description at source))))
                       (sqlite-run db "INSERT INTO procedure VALUES (?, ?, 1)" (list id name))
                       id))))))))))))

  ;; -------------------------------------------------------------------------
  ;; Groups and their summaries
  ;; -------------------------------------------------------------------------

  (define (ids g sql . args)
    (map (lambda (r) (vector-ref r 0)) (sqlite-query (graph-db g) sql args)))

  ;; Ids of the summaries that hold text, oldest first.
  (define (graph-store-summaries g)
    (ids g "SELECT node_id FROM node WHERE kind = 'summary' AND description <> '' ORDER BY node_id"))

  ;; Ids of the summaries whose group changed since their text was written.
  (define (graph-store-unwritten g)
    (ids g "SELECT node_id FROM node WHERE kind = 'summary' AND pending = 1 ORDER BY node_id"))

  ;; Ids of the steps a summary covers, oldest first.
  (define (graph-store-members g summary)
    (ids g "SELECT dst FROM edge WHERE src = ? AND kind = 'summarises' ORDER BY dst" summary))

  ;; How many steps were written since graph-store-set-groups! last ran.
  (define (graph-store-unsplit-count g)
    (car (ids g (string-append "SELECT count(*) FROM node
                 WHERE " a-step " AND node_id > (SELECT node_id FROM split)"))))

  ;; Begins a summary pass: its work is every summary that waits now.
  (define (graph-store-begin-pass! g)
    (call-with-sqlite-transaction (graph-db g)
      (lambda ()
        (sqlite-exec (graph-db g)
          "UPDATE pass SET node_id = (SELECT coalesce(max(node_id), 0) FROM node);
           DELETE FROM pass_summary;
           INSERT INTO pass_summary SELECT node_id FROM node WHERE kind = 'summary' AND pending = 1"))))

  ;; How many steps were written since the last pass began.
  (define (graph-store-steps-since-pass g)
    (car (ids g (string-append "SELECT count(*) FROM node
                 WHERE " a-step " AND node_id > (SELECT node_id FROM pass)"))))

  ;; Ids of the summaries the last pass has still to write.
  (define (graph-store-pass-waiting g)
    (ids g "SELECT node_id FROM pass_summary ORDER BY node_id"))

  (define (common a b) (length (filter (lambda (x) (memv x b)) a)))

  ;; Pairs each group with the old summary it shares most members with, no
  ;; summary twice, as an alist from group to summary id. A tie goes to the
  ;; older summary, then the earlier group.
  (define (match-groups groups old)
    (let loop ((candidates
                (sort (lambda (a b) (> (car a) (car b)))
                      (filter (lambda (c) (> (car c) 0))
                              (apply append
                                     (map (lambda (o)
                                            (map (lambda (grp) (list (common grp (cdr o)) grp (car o)))
                                                 groups))
                                          old)))))
               (acc '()))
      (cond ((null? candidates) acc)
            ((or (assq (cadar candidates) acc)
                 (exists (lambda (m) (eqv? (cdr m) (caddar candidates))) acc))
             (loop (cdr candidates) acc))
            (else (loop (cdr candidates)
                        (cons (cons (cadar candidates) (caddar candidates)) acc))))))

  ;; Makes the summary id cover these steps and no others.
  (define (cover! g id steps t)
    (sqlite-run (graph-db g) "DELETE FROM edge WHERE src = ? AND kind = 'summarises'" (list id))
    (for-each (lambda (m)
                (sqlite-run (graph-db g)
                  "INSERT INTO edge (src, dst, kind, weight, at) VALUES (?, ?, 'summarises', 1.0, ?)"
                  (list id m t)))
              steps))

  ;; Writes an empty summary that waits for its text. Returns its id.
  (define (new-summary! g t)
    (car (ids g "INSERT INTO node (kind, body, description, pending, at)
                 VALUES ('summary', '', '', 1, ?) RETURNING node_id" t)))

  (define (mark-unwritten! g id)
    (sqlite-run (graph-db g) "UPDATE node SET pending = 1 WHERE node_id = ?" (list id)))

  ;; Makes the graph's summaries cover exactly these groups, lists of step
  ;; ids that share none. small lists the groups that get no summary; they
  ;; count only for the group each step is in. A group keeps the summary it matches: with the
  ;; same members nothing is written, and otherwise the summary keeps its
  ;; text but waits to be rewritten. A group that matches none gets a new,
  ;; empty summary, and a summary left without a group is deleted.
  (define graph-store-set-groups!
    (case-lambda
      ((g groups) (set-groups! g groups '()))
      ((g groups small) (set-groups! g groups small))))

  (define (set-groups! g groups small)
    (let ((db (graph-db g)) (t (now)))
      (call-with-sqlite-transaction db
        (lambda ()
          (let* ((groups (map (lambda (grp) (sort < grp)) groups))
                 (old (map (lambda (id) (cons id (graph-store-members g id)))
                           (ids g "SELECT node_id FROM node WHERE kind = 'summary' ORDER BY node_id")))
                 (matched (match-groups groups old)))
            (for-each (lambda (o)
                        (unless (exists (lambda (m) (eqv? (cdr m) (car o))) matched)
                          (cover! g (car o) '() t)
                          (sqlite-run db "DELETE FROM node WHERE node_id = ?" (list (car o)))))
                      old)
            (for-each
             (lambda (grp)
               (let ((m (assq grp matched)))
                 (cond ((not m)
                        (cover! g (new-summary! g t) grp t))
                       ((not (equal? grp (cdr (assv (cdr m) old))))
                        (cover! g (cdr m) grp t)
                        (mark-unwritten! g (cdr m))))))
             groups)
            (write-step-groups! db small)
            (sqlite-run db "UPDATE split SET node_id = (SELECT coalesce(max(node_id), 0) FROM node)" '()))))
      (void)))

  ;; -------------------------------------------------------------------------
  ;; The group of one step
  ;; -------------------------------------------------------------------------

  ;; The edges that say what belongs together. follows joins all steps in
  ;; time and recalled joins an input to whatever its context held. A
  ;; procedure is in no group; its one edge leads to it.
  (define grouping-edges
    "(SELECT src, dst, weight FROM edge WHERE kind NOT IN ('follows', 'recalled', 'summarises')
        AND dst NOT IN (SELECT node_id FROM procedure))")

  ;; Those edges as lists (src dst weight), for a full split.
  (define (graph-store-grouping-edges g)
    (map vector->list
         (sqlite-query (graph-db g) (string-append "SELECT src, dst, weight FROM " grouping-edges) '())))

  ;; The name of a step's group, or #f when there is no such step.
  (define (graph-store-group g id)
    (let ((r (ids g "SELECT grp FROM step_group WHERE node_id = ?" id)))
      (and (pair? r) (car r))))

  ;; The group of the newest step before this one, or #f when there is none.
  (define (group-before g id)
    (let ((r (ids g "SELECT grp FROM step_group WHERE node_id < ? ORDER BY node_id DESC LIMIT 1" id)))
      (and (pair? r) (car r))))

  ;; The group of the newest step, or #f when the graph is empty.
  (define (graph-store-current-group g) (group-before g (greatest-fixnum)))

  (define (set-group! g id grp)
    (sqlite-run (graph-db g) "UPDATE step_group SET grp = ? WHERE node_id = ?" (list grp id)))

  ;; Makes a summary cover the steps of the group grp now, those placed since
  ;; the last full split included, and marks it to be written. A group named
  ;; by a step gets a summary node first, which then names it. Returns the
  ;; summary's id, or #f, changing nothing, when the group has fewer than
  ;; min-size steps or its summary was written for just these.
  (define (graph-store-cover-group! g grp min-size)
    (call-with-sqlite-transaction (graph-db g)
      (lambda ()
        (let ((steps (ids g "SELECT node_id FROM step_group WHERE grp = ? ORDER BY node_id" grp))
              (summary (let ((n (graph-store-get g grp)))
                         (and n (string=? (graph-node-kind n) "summary") n))))
          (cond ((< (length steps) min-size) #f)
                ((and summary (not (graph-node-pending? summary))
                      (equal? steps (graph-store-members g grp)))
                 #f)
                (summary
                 (cover! g grp steps (now))
                 (mark-unwritten! g grp)
                 grp)
                (else
                 (let ((id (new-summary! g (now))))
                   (cover! g id steps (now))
                   (sqlite-run (graph-db g) "UPDATE step_group SET grp = ? WHERE grp = ?" (list id grp))
                   id)))))))

  ;; Sums weight * count over rows, exactly, as the full split does.
  (define (exact-sum rows weight count)
    (apply + (map (lambda (r) (* (exact (vector-ref r weight)) (vector-ref r count))) rows)))

  ;; Moves the newest step to the group a full split would first move it to:
  ;; the one it gains the most modularity from. The group of the step before
  ;; it wins a tie. Returns the group, or #f, changing nothing, when no edge
  ;; that counts joins the step to another.
  (define (graph-store-place! g id)
    (define (query sql . args)
      (sqlite-query (graph-db g) sql args))
    (let ((rows (query (string-append
                         "SELECT s.grp, e.weight, count(*) FROM
                            (SELECT dst AS n, weight FROM " grouping-edges " WHERE src = ?1
                             UNION ALL SELECT src, weight FROM " grouping-edges " WHERE dst = ?1) e
                          JOIN step_group s ON s.node_id = e.n GROUP BY s.grp, e.weight") id)))
      ;; Each group with an edge to the step, and the weight that joins them.
      (define links
        (let ((h (make-eqv-hashtable)))
          (for-each (lambda (r)
                      (hashtable-update! h (vector-ref r 0) (lambda (w) (+ w (exact-sum (list r) 1 2))) 0))
                    rows)
          (vector->list (hashtable-cells h))))
      (define (total c)
        (exact-sum (query (string-append
                            "SELECT weight, count(*) FROM
                               (SELECT weight FROM " grouping-edges " JOIN step_group ON node_id = src WHERE grp = ?1
                                UNION ALL
                                SELECT weight FROM " grouping-edges " JOIN step_group ON node_id = dst WHERE grp = ?1)
                             GROUP BY weight") c)
                   0 1))
      (and (pair? rows)
           (let* ((two-m (* 2 (exact-sum (query (string-append "SELECT weight, count(*) FROM " grouping-edges
                                                               " GROUP BY weight"))
                                         0 1)))
                  (best (louvain-best-group links total two-m (exact-sum rows 1 2) (group-before g id))))
             (set-group! g id best)
             best))))

  ;; Puts a step in the group of the step before it. The first step keeps its own.
  (define (graph-store-stay! g id)
    (let ((grp (group-before g id)))
      (when grp (set-group! g id grp))))

  (define (hashtable-entries->alist h)
    (let-values (((ks vs) (hashtable-entries h)))
      (map cons (vector->list ks) (vector->list vs))))

  )
