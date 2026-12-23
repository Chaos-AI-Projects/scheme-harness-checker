;; sqlite.ss
;; A thin libsqlite3 binding through Chez's FFI.
;;
;; Values cross as follows. A string binds as UTF-8 text, an exact integer
;; as int64, any other real as a double, a bytevector as a BLOB and #f as
;; NULL. Columns read back the same way, with NULL as #f. Rows come back as
;; vectors. A non-OK result code raises an error carrying sqlite3_errmsg.
;;
;; libsqlite3 is loaded lazily on the first open, from the path in the
;; SCHEME_AGENT_LIBSQLITE environment variable when it is set. Otherwise the
;; bare soname libsqlite3.so.0 is tried, then the newest
;; /nix/store/<hash>-sqlite-<version>/lib/libsqlite3.so.0. Importing this
;; library never needs libsqlite3.

(library (scheme-agent sqlite)
  (export sqlite-open
          sqlite-close
          sqlite-exec
          sqlite-query
          sqlite-run
          call-with-sqlite-transaction
          ;; Exported for tests: how /nix/store entries are read and ranked.
          sqlite-store-version
          sqlite-version>?)
  (import (chezscheme))

  (define load-libc (load-shared-object "libc.so.6"))
  (define c-memcpy (foreign-procedure "memcpy" (u8* uptr size_t) uptr))
  (define c-strlen (foreign-procedure "strlen" (uptr) size_t))

  ;; Result codes and column types from sqlite3.h.
  (define SQLITE_OK 0)
  (define SQLITE_ROW 100)
  (define SQLITE_DONE 101)
  (define SQLITE_INTEGER 1)
  (define SQLITE_FLOAT 2)
  (define SQLITE_TEXT 3)
  (define SQLITE_BLOB 4)
  ;; SQLITE_TRANSIENT is ((sqlite3_destructor_type)-1): SQLite copies the
  ;; bound value before the bind call returns.
  (define SQLITE_TRANSIENT -1)

  ;; --- Lazy binding -------------------------------------------------------
  (define ready #f)
  (define sq-open #f)
  (define sq-close #f)
  (define sq-errmsg #f)
  (define sq-prepare #f)
  (define sq-exec #f)
  (define sq-finalize #f)
  (define sq-step #f)
  (define sq-bind-text #f)
  (define sq-bind-blob #f)
  (define sq-bind-int64 #f)
  (define sq-bind-double #f)
  (define sq-bind-null #f)
  (define sq-column-count #f)
  (define sq-column-type #f)
  (define sq-column-int64 #f)
  (define sq-column-double #f)
  (define sq-column-text #f)
  (define sq-column-blob #f)
  (define sq-column-bytes #f)

  ;; --- Finding libsqlite3 -------------------------------------------------
  ;; A store entry is <32-char hash>-sqlite-<version>. Only names whose
  ;; version is all digits and dots qualify, which drops the -dev, -bin and
  ;; -doc outputs.

  (define store-dir "/nix/store")
  (define marker "-sqlite-")

  ;; The version in a store entry name, or #f when the name is not one.
  (define (sqlite-store-version name) (version-of name))

  (define (version-of name)
    (let ((start (+ 32 (string-length marker))))
      (and (> (string-length name) start)
           (string=? (substring name 32 start) marker)
           (let ((v (substring name start (string-length name))))
             (and (char-numeric? (string-ref v 0))
                  (for-all (lambda (c) (or (char-numeric? c) (char=? c #\.)))
                           (string->list v))
                  v)))))

  (define (version->list v)
    (let loop ((cs (string->list v)) (cur '()) (acc '()))
      (define (field) (string->number (list->string (reverse cur))))
      (cond ((null? cs) (reverse (if (null? cur) acc (cons (field) acc))))
            ((char=? (car cs) #\.)
             (loop (cdr cs) '() (if (null? cur) acc (cons (field) acc))))
            (else (loop (cdr cs) (cons (car cs) cur) acc)))))

  (define (version>? a b)
    (let loop ((a (version->list a)) (b (version->list b)))
      (cond ((null? a) #f)
            ((null? b) #t)
            ((> (car a) (car b)) #t)
            ((< (car a) (car b)) #f)
            (else (loop (cdr a) (cdr b))))))

  (define (sqlite-version>? a b) (version>? a b))

  ;; Existing store libraries, newest version first.
  (define (store-libsqlites)
    (if (file-directory? store-dir)
        (let* ((named (filter car
                              (map (lambda (n) (cons (version-of n) n))
                                   (directory-list store-dir))))
               (sorted (sort (lambda (x y) (version>? (car x) (car y))) named)))
          (filter file-exists?
                  (map (lambda (p)
                         (string-append store-dir "/" (cdr p) "/lib/libsqlite3.so.0"))
                       sorted)))
        '()))

  (define (try-load path)
    (guard (exn (#t #f))
      (load-shared-object path)
      #t))

  (define hint-message
    "; set SCHEME_AGENT_LIBSQLITE to the full path of libsqlite3.so.0")

  (define (load-libsqlite!)
    (let ((hint (getenv "SCHEME_AGENT_LIBSQLITE")))
      (if (and hint (not (string=? hint "")))
          (unless (try-load hint)
            (error 'sqlite-open
                   (string-append "cannot load libsqlite3 from " hint hint-message)))
          (unless (or (try-load "libsqlite3.so.0")
                      (exists try-load (store-libsqlites)))
            (error 'sqlite-open
                   (string-append "cannot load libsqlite3.so.0 from the loader path or /nix/store"
                                  hint-message))))))

  (define (init!)
    (unless ready
      (load-libsqlite!)
      (set! sq-open (foreign-procedure "sqlite3_open" (u8* u8*) int))
      (set! sq-close (foreign-procedure "sqlite3_close_v2" (uptr) int))
      (set! sq-errmsg (foreign-procedure "sqlite3_errmsg" (uptr) uptr))
      (set! sq-prepare
            (foreign-procedure "sqlite3_prepare_v2" (uptr u8* int u8* uptr) int))
      (set! sq-exec (foreign-procedure "sqlite3_exec" (uptr u8* uptr uptr uptr) int))
      (set! sq-finalize (foreign-procedure "sqlite3_finalize" (uptr) int))
      (set! sq-step (foreign-procedure "sqlite3_step" (uptr) int))
      (set! sq-bind-text
            (foreign-procedure "sqlite3_bind_text" (uptr int u8* int iptr) int))
      (set! sq-bind-blob
            (foreign-procedure "sqlite3_bind_blob" (uptr int u8* int iptr) int))
      (set! sq-bind-int64
            (foreign-procedure "sqlite3_bind_int64" (uptr int integer-64) int))
      (set! sq-bind-double
            (foreign-procedure "sqlite3_bind_double" (uptr int double) int))
      (set! sq-bind-null (foreign-procedure "sqlite3_bind_null" (uptr int) int))
      (set! sq-column-count (foreign-procedure "sqlite3_column_count" (uptr) int))
      (set! sq-column-type (foreign-procedure "sqlite3_column_type" (uptr int) int))
      (set! sq-column-int64
            (foreign-procedure "sqlite3_column_int64" (uptr int) integer-64))
      (set! sq-column-double
            (foreign-procedure "sqlite3_column_double" (uptr int) double))
      (set! sq-column-text (foreign-procedure "sqlite3_column_text" (uptr int) uptr))
      (set! sq-column-blob (foreign-procedure "sqlite3_column_blob" (uptr int) uptr))
      (set! sq-column-bytes (foreign-procedure "sqlite3_column_bytes" (uptr int) int))
      (set! ready #t)))

  ;; --- Helpers ------------------------------------------------------------

  ;; NUL-terminated UTF-8 copy of a Scheme string.
  (define (c-string s)
    (let* ((u (string->utf8 s))
           (n (bytevector-length u))
           (bv (make-bytevector (+ n 1) 0)))
      (bytevector-copy! u 0 bv 0 n)
      bv))

  ;; Copy n bytes at address p into a fresh bytevector.
  (define (ptr->bytevector p n)
    (let ((bv (make-bytevector n)))
      (when (> n 0) (c-memcpy bv p n))
      bv))

  (define (ptr->string p)
    (if (= p 0) "" (utf8->string (ptr->bytevector p (c-strlen p)))))

  (define (check db rc who)
    (unless (= rc SQLITE_OK)
      (error who (ptr->string (sq-errmsg db)) rc)))

  ;; --- Connections --------------------------------------------------------

  (define-record-type sqlite-db
    (fields (mutable handle)))

  (define (sqlite-open path)
    (init!)
    (let* ((out (make-bytevector 8 0))
           (rc (sq-open (c-string path) out))
           (h (bytevector-u64-native-ref out 0)))
      (unless (= rc SQLITE_OK)
        (let ((msg (if (= h 0) "out of memory" (ptr->string (sq-errmsg h)))))
          (unless (= h 0) (sq-close h))
          (error 'sqlite-open msg path)))
      (make-sqlite-db h)))

  (define (handle-of db who)
    (let ((h (sqlite-db-handle db)))
      (when (= h 0) (error who "database is closed"))
      h))

  (define (sqlite-close db)
    (let ((h (sqlite-db-handle db)))
      (unless (= h 0)
        (sqlite-db-handle-set! db 0)
        (check h (sq-close h) 'sqlite-close))))

  ;; --- Statements ---------------------------------------------------------

  ;; Prepare the first statement of a NUL-terminated SQL buffer. Returns
  ;; the statement handle, or 0 when the SQL holds only whitespace or
  ;; comments.
  (define (prepare h buf who)
    (let* ((out (make-bytevector 8 0))
           (rc (sq-prepare h buf (bytevector-length buf) out 0)))
      (check h rc who)
      (bytevector-u64-native-ref out 0)))

  (define (bind! h stmt params who)
    (let loop ((ps params) (i 1))
      (unless (null? ps)
        (let* ((v (car ps))
               (rc (cond ((string? v)
                          (let ((u (string->utf8 v)))
                            (sq-bind-text stmt i u (bytevector-length u) SQLITE_TRANSIENT)))
                         ((bytevector? v)
                          (sq-bind-blob stmt i v (bytevector-length v) SQLITE_TRANSIENT))
                         ((and (integer? v) (exact? v)) (sq-bind-int64 stmt i v))
                         ((real? v) (sq-bind-double stmt i (inexact v)))
                         ((not v) (sq-bind-null stmt i))
                         (else (error who "cannot bind value" v)))))
          (check h rc who)
          (loop (cdr ps) (+ i 1))))))

  (define (read-column stmt i)
    (let ((t (sq-column-type stmt i)))
      (cond ((= t SQLITE_INTEGER) (sq-column-int64 stmt i))
            ((= t SQLITE_FLOAT) (sq-column-double stmt i))
            ;; column_text/blob come first, then column_bytes, as sqlite3.h
            ;; advises; `let*` keeps that order.
            ((= t SQLITE_TEXT)
             (let* ((p (sq-column-text stmt i))
                    (n (sq-column-bytes stmt i)))
               (utf8->string (ptr->bytevector p n))))
            ((= t SQLITE_BLOB)
             (let* ((p (sq-column-blob stmt i))
                    (n (sq-column-bytes stmt i)))
               (ptr->bytevector p n)))
            (else #f))))

  (define (read-row stmt)
    (let* ((n (sq-column-count stmt))
           (row (make-vector n)))
      (do ((i 0 (+ i 1))) ((= i n) row)
        (vector-set! row i (read-column stmt i)))))

  ;; Run one parameterised statement and return its rows.
  (define (run-statement db sql params who)
    (let* ((h (handle-of db who))
           (buf (c-string sql))
           (stmt (prepare h buf who)))
      (if (= stmt 0)
          '()
          (dynamic-wind
            void
            (lambda ()
              (bind! h stmt params who)
              (let loop ((acc '()))
                (let ((rc (sq-step stmt)))
                  (cond ((= rc SQLITE_ROW) (loop (cons (read-row stmt) acc)))
                        ((= rc SQLITE_DONE) (reverse acc))
                        (else (error who (ptr->string (sq-errmsg h)) rc sql))))))
            (lambda () (sq-finalize stmt))))))

  (define (sqlite-query db sql params)
    (run-statement db sql params 'sqlite-query))

  (define (sqlite-run db sql params)
    (run-statement db sql params 'sqlite-run)
    (void))

  ;; Statements with no parameters and no rows, separated by semicolons,
  ;; through sqlite3_exec, which also handles trigger bodies.
  (define (sqlite-exec db sql)
    (let ((h (handle-of db 'sqlite-exec)))
      (check h (sq-exec h (c-string sql) 0 0 0) 'sqlite-exec)))

  ;; --- Transactions -------------------------------------------------------

  ;; Run thunk inside a transaction and return its value. A raise rolls the
  ;; transaction back and is re-raised to the caller. It is a SAVEPOINT, so
  ;; calls nest: outside any transaction it begins and commits one
  ;; as BEGIN would, and inside one a raise undoes only the inner work,
  ;; while the outer transaction's rollback undoes everything it holds.
  (define (call-with-sqlite-transaction db thunk)
    (sqlite-exec db "SAVEPOINT sa_txn")
    (let ((v (guard (e (#t (guard (ignored (#t #f))
                             (sqlite-exec db "ROLLBACK TO sa_txn")
                             (sqlite-exec db "RELEASE sa_txn"))
                           (raise e)))
               (thunk))))
      (sqlite-exec db "RELEASE sa_txn")
      v))

  )
