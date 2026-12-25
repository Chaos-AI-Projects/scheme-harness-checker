;; graph-store.ss
;; The graph memory, in its own SQLite file. It is the agent's only memory:
;; it replaced a memory store, a knowledge base and a saved conversation.
;;
;; Every step the agent takes is a node: an input, a reasoning block, a
;; tool call, a tool result, a reply or a note. A node never changes
;; except for its description. There is no session column; every
;; conversation sits in the same tables, joined by one `follows` chain
;; that this library writes itself, so recency needs no session.
;;
;; A tool call and its result carry the tool's name as their source. The
;; label a model sees is built from it (graph-node-label), so the user's
;; words, which are instructions, never look like a page a tool fetched.
;;
;; Search reads only a node's description. A body of at most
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
;; Edges carry a weight that decays at read time, halving every
;; graph-half-life seconds since the edge was last strengthened. Adding
;; an edge that exists strengthens it from its decayed weight. Nothing is
;; deleted by decay.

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
          graph-store-spread
          (rename (by-score graph-store-by-score))
          graph-store-set-groups!
          graph-store-summaries
          graph-store-members
          graph-store-unwritten
          graph-store-unsplit-count
          graph-store-revised-ids
          graph-store-revisers
          graph-decayed-weight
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
          graph-half-life
          graph-spread-fanout)
  (import (chezscheme)
          (scheme-agent sqlite)
          (scheme-agent fts))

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
  (define graph-half-life (* 30 86400))
  ;; Spreading follows at most this many of a node's strongest edges.
  (define graph-spread-fanout 5)

  ;; -------------------------------------------------------------------------
  ;; Schema
  ;; -------------------------------------------------------------------------

  ;; The node and edge tables under these names. An upgrade builds the new
  ;; ones beside the old.
  (define (tables node edge)
    (string-append "
    CREATE TABLE " node " (
      node_id     INTEGER PRIMARY KEY AUTOINCREMENT,
      kind        TEXT NOT NULL CHECK (kind IN
                    ('input','reasoning','tool_call','tool_result','reply','note','summary')),
      body        TEXT NOT NULL,
      description TEXT NOT NULL,
      pending     INTEGER NOT NULL CHECK (pending IN (0, 1)),
      at          INTEGER NOT NULL,
      source      TEXT);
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
    CREATE TRIGGER node_ai AFTER INSERT ON node BEGIN
      INSERT INTO node_fts(rowid, description) VALUES (new.node_id, new.description);
    END;
    CREATE TRIGGER node_au AFTER UPDATE OF description ON node BEGIN
      INSERT INTO node_fts(node_fts, rowid, description)
        VALUES ('delete', old.node_id, old.description);
      INSERT INTO node_fts(rowid, description) VALUES (new.node_id, new.description);
    END;
    CREATE TRIGGER node_ad AFTER DELETE ON node BEGIN
      INSERT INTO node_fts(node_fts, rowid, description)
        VALUES ('delete', old.node_id, old.description);
    END;
    PRAGMA user_version = 3;")

  (define schema
    (string-append (tables "node" "edge")
                   "CREATE VIRTUAL TABLE node_fts USING fts5(description,
                      content='node', content_rowid='node_id');"
                   indexes))

  ;; Brings a graph file from before summaries to this schema. SQLite can
  ;; not alter a CHECK, so the tables are copied; dropping the old ones
  ;; takes their triggers and index along, and node_fts finds node by name.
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

  (define (source-column? db)
    (pair? (sqlite-query db "SELECT 1 FROM pragma_table_info('node') WHERE name = 'source'" '())))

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
  ;; not known, and the kind itself for the rest. The user's words are an
  ;; input or what the ask_user tool returned.
  (define (graph-node-label n)
    (let ((kind (graph-node-kind n)) (source (graph-node-source n)))
      (cond ((string=? kind "input") "user")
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
           "SELECT node_id FROM node WHERE kind <> 'summary' ORDER BY node_id DESC LIMIT ?" (list (max n 0)))))

  ;; Ids of nodes still carrying a stand-in description, oldest first.
  (define (graph-store-pending g)
    (map (lambda (r) (vector-ref r 0))
         (sqlite-query (graph-db g)
           "SELECT node_id FROM node WHERE pending = 1 AND kind <> 'summary' ORDER BY node_id" '())))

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
       ;; A non-number stored here would break every later decay read.
       (unless (or (not at) (real? at))
         (error 'graph-store-add-node! "time must be a number of seconds" at))
       (let* ((long? (> (string-length body) graph-description-limit))
              (description (if long? (substring body 0 graph-description-limit) body))
              (at (or at (now)))
              (db (graph-db g)))
         (call-with-sqlite-transaction db
           (lambda ()
             ;; let*, not let: prev must be read before the insert.
             (let* ((prev (sqlite-query db "SELECT max(node_id) FROM node WHERE kind <> 'summary'" '()))
                   (id (vector-ref
                        (car (sqlite-query db
                               "INSERT INTO node (kind, body, description, pending, at, source)
                                VALUES (?, ?, ?, ?, ?, ?) RETURNING node_id"
                               (list kind body description (if long? 1 0) at source)))
                        0)))
               (let ((p (vector-ref (car prev) 0)))
                 (when p
                   (sqlite-run db
                     "INSERT INTO edge (src, dst, kind, weight, at) VALUES (?, ?, 'follows', 1.0, ?)"
                     (list id p at))))
               id)))))))

  ;; Replaces a node's description and clears its pending flag. Returns
  ;; #f when no node has this id.
  (define (graph-store-set-description! g id text)
    (cond ((blank? text)
           (error 'graph-store-set-description! "description must not be empty"))
          ((> (string-length text) graph-description-limit)
           (error 'graph-store-set-description!
                  (format "description is ~a characters; the limit is ~a"
                          (string-length text) graph-description-limit))))
    (pair? (sqlite-query (graph-db g)
             "UPDATE node SET description = ?, pending = 0 WHERE node_id = ? RETURNING node_id"
             (list text id))))

  ;; -------------------------------------------------------------------------
  ;; Edges and decay
  ;; -------------------------------------------------------------------------

  ;; weight halved for every graph-half-life seconds from since to t. A
  ;; clock behind since leaves the weight as it is.
  (define (graph-decayed-weight weight since t)
    (* weight (expt 2.0 (- (/ (max 0 (- t since)) graph-half-life)))))

  ;; Adds weight to the edge src -> dst of this kind, starting from its
  ;; decayed weight at time at, or writes the edge when it is new. A
  ;; revises edge also empties the summaries over the note it hides.
  (define graph-store-add-edge!
    (case-lambda
      ((g src dst kind weight) (graph-store-add-edge! g src dst kind weight (now)))
      ((g src dst kind weight at)
       (unless (member kind graph-edge-kinds)
         (error 'graph-store-add-edge! "unknown edge kind" kind))
       (unless (and (real? weight) (finite? weight) (> weight 0))
         (error 'graph-store-add-edge! "weight must be positive and finite" weight))
       (let ((db (graph-db g)))
         (call-with-sqlite-transaction db
           (lambda ()
             (let* ((old (sqlite-query db
                           "SELECT weight, at FROM edge WHERE src = ? AND dst = ? AND kind = ?"
                           (list src dst kind)))
                    (old-w (if (pair? old) (vector-ref (car old) 0) 0.0))
                    (old-at (if (pair? old) (vector-ref (car old) 1) at))
                    ;; Both weights are brought to the later of the two
                    ;; times, so a strengthening dated before the edge's
                    ;; clock (an import, a clock stepped back) adds its
                    ;; decayed weight and never rewinds the clock.
                    (t (max at old-at)))
               (sqlite-run db
                 "INSERT INTO edge (src, dst, kind, weight, at) VALUES (?, ?, ?, ?, ?)
                  ON CONFLICT (src, dst, kind) DO UPDATE SET weight = excluded.weight,
                                                             at = excluded.at"
                 (list src dst kind
                       (inexact (+ (graph-decayed-weight old-w old-at t)
                                   (graph-decayed-weight weight at t)))
                       t)))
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

  ;; The decayed weight of the edge src -> dst of this kind at time t, or
  ;; #f when there is no such edge.
  (define graph-store-edge-weight
    (case-lambda
      ((g src dst kind) (graph-store-edge-weight g src dst kind (now)))
      ((g src dst kind t)
       (let ((rows (sqlite-query (graph-db g)
                     "SELECT weight, at FROM edge WHERE src = ? AND dst = ? AND kind = ?"
                     (list src dst kind))))
         (and (pair? rows)
              (graph-decayed-weight (vector-ref (car rows) 0) (vector-ref (car rows) 1) t))))))

  ;; -------------------------------------------------------------------------
  ;; Search and spreading
  ;; -------------------------------------------------------------------------

  ;; Nodes whose description matches any word of text, best bm25 first,
  ;; at most k, as (id . score) pairs. bm25 is negative for a match, so
  ;; the score is its negation and higher is better. Given a kind, only
  ;; nodes of that kind are searched; the symbol step stands for every
  ;; kind but summary, user for what the user typed: an input, or a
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
                  (if kind
                      (sqlite-query (graph-db g)
                        "SELECT node_fts.rowid, bm25(node_fts) FROM node_fts
                           JOIN node ON node.node_id = node_fts.rowid
                         WHERE node_fts MATCH ?1 AND (node.kind = ?2 OR (?2 = 'step' AND node.kind <> 'summary')
                                OR (?2 = 'user' AND (node.kind = 'input' OR
                                      (node.kind = 'tool_result' AND node.source = 'ask_user')))
                                OR (?2 = 'topic' AND node.kind IN ('input', 'tool_result', 'note')))
                         ORDER BY bm25(node_fts), node_fts.rowid LIMIT ?3"
                        (list q (if (symbol? kind) (symbol->string kind) kind) (max k 0)))
                      (sqlite-query (graph-db g)
                        "SELECT rowid, bm25(node_fts) FROM node_fts WHERE node_fts MATCH ?
                         ORDER BY bm25(node_fts), rowid LIMIT ?"
                        (list q (max k 0))))))))))

  ;; The graph-spread-fanout neighbours of id with the strongest decayed
  ;; weight at time t, edges walked both ways, as (neighbour . weight).
  ;; Two edges to one neighbour count once, at the stronger weight. A
  ;; neighbour for which (skip? neighbour) holds takes no place.
  (define (strongest-neighbours g id t skip?)
    (let ((best (make-eqv-hashtable)))
      (for-each (lambda (r)
                  (let ((n (vector-ref r 0))
                        (w (graph-decayed-weight (vector-ref r 1) (vector-ref r 2) t)))
                    (hashtable-update! best n (lambda (old) (max old w)) 0.0)))
                (sqlite-query (graph-db g)
                  "SELECT dst, weight, at FROM edge WHERE src = ? AND kind <> 'summarises'
                   UNION ALL
                   SELECT src, weight, at FROM edge WHERE dst = ? AND kind <> 'summarises'"
                  (list id id)))
      (let-values (((ns ws) (hashtable-entries best)))
        (take-at-most
         (sort by-score (filter (lambda (p) (not (skip? (car p))))
                                (map cons (vector->list ns) (vector->list ws))))
         graph-spread-fanout))))

  ;; Higher score first, then smaller id.
  (define (by-score a b)
    (or (> (cdr a) (cdr b))
        (and (= (cdr a) (cdr b)) (< (car a) (car b)))))

  ;; Spreads from seeds, a list of (id . score), at most hops edges out.
  ;; Crossing an edge of decayed weight w scales a score by w / (1 + w):
  ;; a unit edge halves it, and no edge lifts a node above the node it
  ;; was reached from, however often it was strengthened. A node reached
  ;; more than once keeps its best score. Returns (id . score) for the
  ;; seeds and every node reached, best first.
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
  (define graph-store-spread
    (case-lambda
      ((g seeds hops) (graph-store-spread g seeds hops (now)))
      ((g seeds hops t)
       (let ((score (make-eqv-hashtable)))
         (define (offer! id s)
           (and (> s (hashtable-ref score id -inf.0))
                (begin (hashtable-set! score id s) #t)))
         (for-each (lambda (p) (offer! (car p) (cdr p))) seeds)
         (let loop ((frontier (map car (sort by-score (hashtable-entries->alist score))))
                    (hop 0))
           (unless (or (null? frontier) (>= hop hops))
             ;; Scores as the hop begins. Both the scores spread and the
             ;; skip test read this copy, never the table the hop writes.
             (let* ((before (hashtable-copy score))
                    (start (map (lambda (id) (cons id (hashtable-ref before id 0.0))) frontier))
                    (next (make-eqv-hashtable)))
               (for-each
                (lambda (p)
                  (let ((s (cdr p)))
                    (for-each (lambda (nw)
                                (let ((w (cdr nw)))
                                  (when (offer! (car nw) (* s (/ w (+ 1.0 w))))
                                    (hashtable-set! next (car nw) #t))))
                              (strongest-neighbours
                               g (car p) t
                               (lambda (n) (>= (hashtable-ref before n -inf.0) s))))))
                start)
               (loop (sort < (vector->list (hashtable-keys next))) (+ hop 1)))))
         (sort by-score (hashtable-entries->alist score))))))

  ;; Ids of the nodes a revision hides: every note some later note
  ;; revises, and each tool call such a note is result_of. The call holds
  ;; the note's text in its input, so hiding only the note would leave the
  ;; old text in context and search.
  (define (graph-store-revised-ids g)
    (map (lambda (r) (vector-ref r 0))
         (sqlite-query (graph-db g)
           "SELECT dst FROM edge WHERE kind = 'revises'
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
    (car (ids g "SELECT count(*) FROM node
                 WHERE kind <> 'summary' AND node_id > (SELECT node_id FROM split)")))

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

  ;; Makes the graph's summaries cover exactly these groups, lists of step
  ;; ids that share none. A group keeps the summary it matches: with the
  ;; same members nothing is written, and otherwise the summary keeps its
  ;; text but waits to be rewritten. A group that matches none gets a new,
  ;; empty summary, and a summary left without a group is deleted.
  (define (graph-store-set-groups! g groups)
    (let ((db (graph-db g)) (t (now)))
      (call-with-sqlite-transaction db
        (lambda ()
          (let* ((groups (map (lambda (grp) (sort < grp)) groups))
                 (old (map (lambda (id) (cons id (graph-store-members g id)))
                           (ids g "SELECT node_id FROM node WHERE kind = 'summary' ORDER BY node_id")))
                 (matched (match-groups groups old)))
            (define (cover! id grp)
              (sqlite-run db "DELETE FROM edge WHERE src = ? AND kind = 'summarises'" (list id))
              (for-each (lambda (m)
                          (sqlite-run db
                            "INSERT INTO edge (src, dst, kind, weight, at) VALUES (?, ?, 'summarises', 1.0, ?)"
                            (list id m t)))
                        grp))
            (for-each (lambda (o)
                        (unless (exists (lambda (m) (eqv? (cdr m) (car o))) matched)
                          (cover! (car o) '())
                          (sqlite-run db "DELETE FROM node WHERE node_id = ?" (list (car o)))))
                      old)
            (for-each
             (lambda (grp)
               (let ((m (assq grp matched)))
                 (cond ((not m)
                        (cover! (car (ids g "INSERT INTO node (kind, body, description, pending, at)
                                             VALUES ('summary', '', '', 1, ?) RETURNING node_id" t))
                                grp))
                       ((not (equal? grp (cdr (assv (cdr m) old))))
                        (cover! (cdr m) grp)
                        (sqlite-run db "UPDATE node SET pending = 1 WHERE node_id = ?"
                                    (list (cdr m)))))))
             groups)
            (sqlite-run db "UPDATE split SET node_id = (SELECT coalesce(max(node_id), 0) FROM node)" '()))))
      (void)))

  (define (hashtable-entries->alist h)
    (let-values (((ks vs) (hashtable-entries h)))
      (map cons (vector->list ks) (vector->list vs))))

  )
