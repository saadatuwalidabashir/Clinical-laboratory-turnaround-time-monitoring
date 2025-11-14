;; Clinical Laboratory Turnaround Time Monitoring System
;; Tracks specimen processing times, identifies bottlenecks, and optimizes workflow

;; Constants
(define-constant contract-owner tx-sender)
(define-constant err-not-authorized (err u100))
(define-constant err-specimen-not-found (err u101))
(define-constant err-invalid-status (err u102))
(define-constant err-already-exists (err u103))
(define-constant err-invalid-time (err u104))
(define-constant err-benchmark-not-found (err u105))
(define-constant err-delay-not-found (err u106))

;; Processing status constants
(define-constant status-received u1)
(define-constant status-in-analysis u2)
(define-constant status-in-verification u3)
(define-constant status-completed u4)

;; Data Variables
(define-data-var specimen-counter uint u0)
(define-data-var delay-counter uint u0)
(define-data-var benchmark-counter uint u0)

;; Data Maps

;; Store specimen tracking information
(define-map specimens
  { specimen-id: uint }
  {
    accession-number: (string-ascii 50),
    test-type: (string-ascii 50),
    received-time: uint,
    analysis-start-time: uint,
    verification-start-time: uint,
    completed-time: uint,
    status: uint,
    priority: bool,
    submitter: principal
  }
)

;; Store TAT benchmarks for different test types
(define-map tat-benchmarks
  { benchmark-id: uint }
  {
    test-type: (string-ascii 50),
    target-tat-minutes: uint,
    is-active: bool,
    created-by: principal
  }
)

;; Store delay documentation
(define-map delays
  { delay-id: uint }
  {
    specimen-id: uint,
    delay-category: (string-ascii 50),
    delay-reason: (string-ascii 200),
    delay-duration-minutes: uint,
    recorded-by: principal,
    recorded-at: uint
  }
)

;; Map test type to benchmark ID for quick lookup
(define-map test-type-benchmark
  { test-type: (string-ascii 50) }
  { benchmark-id: uint }
)

;; Track performance metrics per test type
(define-map performance-metrics
  { test-type: (string-ascii 50) }
  {
    total-specimens: uint,
    total-tat-minutes: uint,
    specimens-on-time: uint,
    specimens-delayed: uint
  }
)

;; Authorization check
(define-private (is-authorized)
  (is-eq tx-sender contract-owner)
)

;; Read-only functions

(define-read-only (get-specimen (specimen-id uint))
  (map-get? specimens { specimen-id: specimen-id })
)

(define-read-only (get-benchmark (benchmark-id uint))
  (map-get? tat-benchmarks { benchmark-id: benchmark-id })
)

(define-read-only (get-delay (delay-id uint))
  (map-get? delays { delay-id: delay-id })
)

(define-read-only (get-benchmark-for-test-type (test-type (string-ascii 50)))
  (match (map-get? test-type-benchmark { test-type: test-type })
    benchmark-ref (map-get? tat-benchmarks { benchmark-id: (get benchmark-id benchmark-ref) })
    none
  )
)

(define-read-only (get-performance-metrics (test-type (string-ascii 50)))
  (default-to
    { total-specimens: u0, total-tat-minutes: u0, specimens-on-time: u0, specimens-delayed: u0 }
    (map-get? performance-metrics { test-type: test-type })
  )
)

(define-read-only (get-specimen-counter)
  (var-get specimen-counter)
)

(define-read-only (get-delay-counter)
  (var-get delay-counter)
)

(define-read-only (get-benchmark-counter)
  (var-get benchmark-counter)
)

(define-read-only (calculate-tat-minutes (start-time uint) (end-time uint))
  (if (>= end-time start-time)
    (ok (/ (- end-time start-time) u60))
    err-invalid-time
  )
)

;; Check if specimen exceeds TAT benchmark
(define-read-only (is-specimen-delayed (specimen-id uint))
  (match (map-get? specimens { specimen-id: specimen-id })
    specimen
      (match (get-benchmark-for-test-type (get test-type specimen))
        benchmark
          (if (and (> (get completed-time specimen) u0)
                   (> (get received-time specimen) u0))
            (let
              (
                (actual-tat (/ (- (get completed-time specimen) (get received-time specimen)) u60))
                (target-tat (get target-tat-minutes benchmark))
              )
              (ok (> actual-tat target-tat))
            )
            (ok false)
          )
        (ok false)
      )
    err-specimen-not-found
  )
)

;; Public functions

;; Register new specimen
(define-public (register-specimen 
    (accession-number (string-ascii 50))
    (test-type (string-ascii 50))
    (priority bool))
  (let
    (
      (new-id (+ (var-get specimen-counter) u1))
      (current-time (unwrap-panic (get-block-info? time (- block-height u1))))
    )
    (map-set specimens
      { specimen-id: new-id }
      {
        accession-number: accession-number,
        test-type: test-type,
        received-time: current-time,
        analysis-start-time: u0,
        verification-start-time: u0,
        completed-time: u0,
        status: status-received,
        priority: priority,
        submitter: tx-sender
      }
    )
    (var-set specimen-counter new-id)
    (ok new-id)
  )
)

;; Update specimen status to in-analysis
(define-public (start-analysis (specimen-id uint))
  (match (map-get? specimens { specimen-id: specimen-id })
    specimen
      (let
        (
          (current-time (unwrap-panic (get-block-info? time (- block-height u1))))
        )
        (if (is-eq (get status specimen) status-received)
          (begin
            (map-set specimens
              { specimen-id: specimen-id }
              (merge specimen { 
                analysis-start-time: current-time,
                status: status-in-analysis 
              })
            )
            (ok true)
          )
          err-invalid-status
        )
      )
    err-specimen-not-found
  )
)

;; Update specimen status to in-verification
(define-public (start-verification (specimen-id uint))
  (match (map-get? specimens { specimen-id: specimen-id })
    specimen
      (let
        (
          (current-time (unwrap-panic (get-block-info? time (- block-height u1))))
        )
        (if (is-eq (get status specimen) status-in-analysis)
          (begin
            (map-set specimens
              { specimen-id: specimen-id }
              (merge specimen { 
                verification-start-time: current-time,
                status: status-in-verification 
              })
            )
            (ok true)
          )
          err-invalid-status
        )
      )
    err-specimen-not-found
  )
)

;; Complete specimen processing and update metrics
(define-public (complete-specimen (specimen-id uint))
  (match (map-get? specimens { specimen-id: specimen-id })
    specimen
      (let
        (
          (current-time (unwrap-panic (get-block-info? time (- block-height u1))))
          (test-type (get test-type specimen))
          (tat-minutes (/ (- current-time (get received-time specimen)) u60))
        )
        (if (is-eq (get status specimen) status-in-verification)
          (begin
            (map-set specimens
              { specimen-id: specimen-id }
              (merge specimen { 
                completed-time: current-time,
                status: status-completed 
              })
            )
            (unwrap-panic (update-performance-metrics specimen-id test-type tat-minutes))
            (ok true)
          )
          err-invalid-status
        )
      )
    err-specimen-not-found
  )
)

;; Update performance metrics after specimen completion
(define-private (update-performance-metrics (specimen-id uint) (test-type (string-ascii 50)) (tat-minutes uint))
  (let
    (
      (current-metrics (get-performance-metrics test-type))
      (delayed-check (is-specimen-delayed specimen-id))
      (is-delayed (if (is-ok delayed-check) (unwrap-panic delayed-check) false))
    )
    (map-set performance-metrics
      { test-type: test-type }
      {
        total-specimens: (+ (get total-specimens current-metrics) u1),
        total-tat-minutes: (+ (get total-tat-minutes current-metrics) tat-minutes),
        specimens-on-time: (if is-delayed 
                             (get specimens-on-time current-metrics)
                             (+ (get specimens-on-time current-metrics) u1)),
        specimens-delayed: (if is-delayed 
                             (+ (get specimens-delayed current-metrics) u1)
                             (get specimens-delayed current-metrics))
      }
    )
    (ok true)
  )
)

;; Create TAT benchmark for test type (admin only)
(define-public (create-benchmark 
    (test-type (string-ascii 50))
    (target-tat-minutes uint))
  (if (is-authorized)
    (let
      (
        (new-id (+ (var-get benchmark-counter) u1))
      )
      (map-set tat-benchmarks
        { benchmark-id: new-id }
        {
          test-type: test-type,
          target-tat-minutes: target-tat-minutes,
          is-active: true,
          created-by: tx-sender
        }
      )
      (map-set test-type-benchmark
        { test-type: test-type }
        { benchmark-id: new-id }
      )
      (var-set benchmark-counter new-id)
      (ok new-id)
    )
    err-not-authorized
  )
)

;; Update benchmark (admin only)
(define-public (update-benchmark 
    (benchmark-id uint)
    (target-tat-minutes uint)
    (is-active bool))
  (if (is-authorized)
    (match (map-get? tat-benchmarks { benchmark-id: benchmark-id })
      benchmark
        (begin
          (map-set tat-benchmarks
            { benchmark-id: benchmark-id }
            (merge benchmark {
              target-tat-minutes: target-tat-minutes,
              is-active: is-active
            })
          )
          (ok true)
        )
      err-benchmark-not-found
    )
    err-not-authorized
  )
)

;; Document delay for a specimen
(define-public (record-delay
    (specimen-id uint)
    (delay-category (string-ascii 50))
    (delay-reason (string-ascii 200))
    (delay-duration-minutes uint))
  (match (map-get? specimens { specimen-id: specimen-id })
    specimen
      (let
        (
          (new-id (+ (var-get delay-counter) u1))
          (current-time (unwrap-panic (get-block-info? time (- block-height u1))))
        )
        (map-set delays
          { delay-id: new-id }
          {
            specimen-id: specimen-id,
            delay-category: delay-category,
            delay-reason: delay-reason,
            delay-duration-minutes: delay-duration-minutes,
            recorded-by: tx-sender,
            recorded-at: current-time
          }
        )
        (var-set delay-counter new-id)
        (ok new-id)
      )
    err-specimen-not-found
  )
)

;; Get average TAT for a test type
(define-read-only (get-average-tat (test-type (string-ascii 50)))
  (let
    (
      (metrics (get-performance-metrics test-type))
      (total-specimens (get total-specimens metrics))
      (total-tat (get total-tat-minutes metrics))
    )
    (if (> total-specimens u0)
      (ok (/ total-tat total-specimens))
      (ok u0)
    )
  )
)

;; Get on-time percentage for a test type
(define-read-only (get-on-time-percentage (test-type (string-ascii 50)))
  (let
    (
      (metrics (get-performance-metrics test-type))
      (total-specimens (get total-specimens metrics))
      (on-time-specimens (get specimens-on-time metrics))
    )
    (if (> total-specimens u0)
      (ok (/ (* on-time-specimens u100) total-specimens))
      (ok u0)
    )
  )
)


;; title: turnaround-time-tracker
;; version:
;; summary:
;; description:

;; traits
;;

;; token definitions
;;

;; constants
;;

;; data vars
;;

;; data maps
;;

;; public functions
;;

;; read only functions
;;

;; private functions
;;

