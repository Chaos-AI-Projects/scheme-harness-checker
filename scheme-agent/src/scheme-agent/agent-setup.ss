;; agent-setup.ss
;; Agent construction helper, kept out of main.ss so it can be imported and
;; unit-tested.

(library (scheme-agent agent-setup)
  (export build-agent)
  (import (chezscheme)
          (scheme-agent agent-loop)
          (scheme-agent graph-store)
          (scheme-agent tools graph))

  ;; Build an agent on the graph memory, its only memory.
  ;;
  ;; client          -- an llm-client record
  ;; system-prompt   -- string; the graph tools' two sentences are appended
  ;; base-tools      -- list of tool records (e.g. rest-api, scheme-eval);
  ;;                    the memory_* tools are appended
  ;; max-iterations  -- positive integer
  ;; graph-path      -- the graph's SQLite file, or ":memory:" for a graph
  ;;                    that ends with the process
  (define (build-agent client system-prompt base-tools max-iterations graph-path)
    (let ((g (make-graph-store graph-path)))
      (make-agent client
                  (string-append system-prompt "\n\n" graph-tools-prompt-addendum)
                  (append base-tools (make-graph-tools g))
                  max-iterations g)))

  )
