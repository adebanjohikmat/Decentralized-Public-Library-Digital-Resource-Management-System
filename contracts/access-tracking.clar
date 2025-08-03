;; Computer and Internet Access Tracking Contract
;; Ensures equitable access to technology resources

;; Constants
(define-constant CONTRACT-OWNER tx-sender)
(define-constant ERR-NOT-AUTHORIZED (err u200))
(define-constant ERR-INVALID-INPUT (err u201))
(define-constant ERR-RESOURCE-NOT-FOUND (err u202))
(define-constant ERR-STATION-OCCUPIED (err u203))
(define-constant ERR-TIME-LIMIT-EXCEEDED (err u204))
(define-constant ERR-RESERVATION-CONFLICT (err u205))

;; Data Variables
(define-data-var contract-admin principal CONTRACT-OWNER)
(define-data-var total-stations uint u0)
(define-data-var total-sessions uint u0)
(define-data-var default-session-limit uint u7200) ;; 2 hours in blocks

;; Data Maps
(define-map computer-stations
  { station-id: uint }
  {
    library-id: uint,
    station-type: (string-ascii 20),
    capabilities: (list 10 (string-ascii 30)),
    status: (string-ascii 20),
    current-user: (optional principal),
    session-start: (optional uint),
    maintenance-due: uint,
    total-usage-time: uint
  }
)

(define-map user-sessions
  { session-id: uint }
  {
    user-id: principal,
    station-id: uint,
    start-time: uint,
    end-time: (optional uint),
    session-type: (string-ascii 20),
    data-usage: uint,
    active: bool
  }
)

(define-map user-quotas
  { user-id: principal }
  {
    daily-limit: uint,
    weekly-limit: uint,
    daily-usage: uint,
    weekly-usage: uint,
    last-reset-day: uint,
    last-reset-week: uint,
    priority-level: uint
  }
)

(define-map reservations
  { reservation-id: uint }
  {
    user-id: principal,
    station-id: uint,
    reserved-time: uint,
    duration: uint,
    status: (string-ascii 20),
    created-at: uint
  }
)

(define-map station-queue
  { station-id: uint }
  { waiting-users: (list 20 principal) }
)

(define-map usage-statistics
  { date: uint }
  {
    total-sessions: uint,
    total-usage-time: uint,
    peak-usage-hour: uint,
    average-session-length: uint
  }
)

;; Private Functions
(define-private (is-admin (user principal))
  (is-eq user (var-get contract-admin))
)

(define-private (is-station-available (station-id uint))
  (match (map-get? computer-stations { station-id: station-id })
    station-data
    (and
      (is-eq (get status station-data) "available")
      (is-none (get current-user station-data))
    )
    false
  )
)

(define-private (get-current-day)
  (/ block-height u144) ;; Assuming 144 blocks per day
)

(define-private (get-current-week)
  (/ (get-current-day) u7)
)

(define-private (update-user-quota (user-id principal) (usage-time uint))
  (let ((current-day (get-current-day))
        (current-week (get-current-week)))
    (match (map-get? user-quotas { user-id: user-id })
      quota-data
      (let ((daily-usage (if (is-eq (get last-reset-day quota-data) current-day)
                            (get daily-usage quota-data)
                            u0))
            (weekly-usage (if (is-eq (get last-reset-week quota-data) current-week)
                             (get weekly-usage quota-data)
                             u0)))
        (map-set user-quotas
          { user-id: user-id }
          (merge quota-data {
            daily-usage: (+ daily-usage usage-time),
            weekly-usage: (+ weekly-usage usage-time),
            last-reset-day: current-day,
            last-reset-week: current-week
          })
        )
      )
      ;; Create new quota entry
      (map-set user-quotas
        { user-id: user-id }
        {
          daily-limit: u7200,
          weekly-limit: u36000,
          daily-usage: usage-time,
          weekly-usage: usage-time,
          last-reset-day: current-day,
          last-reset-week: current-week,
          priority-level: u1
        }
      )
    )
  )
)

;; Public Functions

;; Add a new computer station
(define-public (add-station
  (library-id uint)
  (station-type (string-ascii 20))
  (capabilities (list 10 (string-ascii 30)))
)
  (let ((station-id (+ (var-get total-stations) u1)))
    (asserts! (is-admin tx-sender) ERR-NOT-AUTHORIZED)
    (asserts! (> (len station-type) u0) ERR-INVALID-INPUT)

    (map-set computer-stations
      { station-id: station-id }
      {
        library-id: library-id,
        station-type: station-type,
        capabilities: capabilities,
        status: "available",
        current-user: none,
        session-start: none,
        maintenance-due: (+ block-height u100800), ;; 30 days
        total-usage-time: u0
      }
    )

    (map-set station-queue
      { station-id: station-id }
      { waiting-users: (list) }
    )

    (var-set total-stations station-id)
    (ok station-id)
  )
)

;; Start a session on a computer station
(define-public (start-session (station-id uint) (session-type (string-ascii 20)))
  (let ((session-id (+ (var-get total-sessions) u1))
        (station-data (unwrap! (map-get? computer-stations { station-id: station-id }) ERR-RESOURCE-NOT-FOUND)))

    (asserts! (is-station-available station-id) ERR-STATION-OCCUPIED)
    (asserts! (> (len session-type) u0) ERR-INVALID-INPUT)

    ;; Update station status
    (map-set computer-stations
      { station-id: station-id }
      (merge station-data {
        status: "occupied",
        current-user: (some tx-sender),
        session-start: (some block-height)
      })
    )

    ;; Create session record
    (map-set user-sessions
      { session-id: session-id }
      {
        user-id: tx-sender,
        station-id: station-id,
        start-time: block-height,
        end-time: none,
        session-type: session-type,
        data-usage: u0,
        active: true
      }
    )

    (var-set total-sessions session-id)
    (ok session-id)
  )
)

;; End a session
(define-public (end-session (session-id uint))
  (let ((session-data (unwrap! (map-get? user-sessions { session-id: session-id }) ERR-RESOURCE-NOT-FOUND))
        (station-data (unwrap! (map-get? computer-stations { station-id: (get station-id session-data) }) ERR-RESOURCE-NOT-FOUND)))

    (asserts! (is-eq (get user-id session-data) tx-sender) ERR-NOT-AUTHORIZED)
    (asserts! (get active session-data) ERR-INVALID-INPUT)

    (let ((session-duration (- block-height (get start-time session-data))))
      ;; Update session record
      (map-set user-sessions
        { session-id: session-id }
        (merge session-data {
          end-time: (some block-height),
          active: false
        })
      )

      ;; Update station status
      (map-set computer-stations
        { station-id: (get station-id session-data) }
        (merge station-data {
          status: "available",
          current-user: none,
          session-start: none,
          total-usage-time: (+ (get total-usage-time station-data) session-duration)
        })
      )

      ;; Update user quota
      (update-user-quota tx-sender session-duration)

      (ok session-duration)
    )
  )
)

;; Make a reservation
(define-public (make-reservation (station-id uint) (reserved-time uint) (duration uint))
  (let ((reservation-id (+ (var-get total-sessions) u1)))
    (asserts! (> duration u0) ERR-INVALID-INPUT)
    (asserts! (> reserved-time block-height) ERR-INVALID-INPUT)
    (asserts! (< duration (var-get default-session-limit)) ERR-TIME-LIMIT-EXCEEDED)

    ;; Check for conflicts (simplified)
    (asserts! (is-some (map-get? computer-stations { station-id: station-id })) ERR-RESOURCE-NOT-FOUND)

    (map-set reservations
      { reservation-id: reservation-id }
      {
        user-id: tx-sender,
        station-id: station-id,
        reserved-time: reserved-time,
        duration: duration,
        status: "active",
        created-at: block-height
      }
    )

    (ok reservation-id)
  )
)

;; Join station queue
(define-public (join-queue (station-id uint))
  (match (map-get? station-queue { station-id: station-id })
    queue-data
    (let ((current-queue (get waiting-users queue-data)))
      (asserts! (< (len current-queue) u20) ERR-INVALID-INPUT)
      (asserts! (is-none (index-of current-queue tx-sender)) ERR-INVALID-INPUT)

      (map-set station-queue
        { station-id: station-id }
        { waiting-users: (unwrap! (as-max-len? (append current-queue tx-sender) u20) ERR-INVALID-INPUT) }
      )

      (ok (len current-queue))
    )
    ERR-RESOURCE-NOT-FOUND
  )
)

;; Update station maintenance status
(define-public (update-maintenance (station-id uint) (status (string-ascii 20)))
  (let ((station-data (unwrap! (map-get? computer-stations { station-id: station-id }) ERR-RESOURCE-NOT-FOUND)))
    (asserts! (is-admin tx-sender) ERR-NOT-AUTHORIZED)

    (map-set computer-stations
      { station-id: station-id }
      (merge station-data {
        status: status,
        maintenance-due: (+ block-height u100800)
      })
    )

    (ok true)
  )
)

;; Read-only Functions

;; Get station information
(define-read-only (get-station (station-id uint))
  (map-get? computer-stations { station-id: station-id })
)

;; Get user session information
(define-read-only (get-session (session-id uint))
  (map-get? user-sessions { session-id: session-id })
)

;; Get user quota information
(define-read-only (get-user-quota (user-id principal))
  (map-get? user-quotas { user-id: user-id })
)

;; Get station queue
(define-read-only (get-queue (station-id uint))
  (map-get? station-queue { station-id: station-id })
)

;; Check if user can start session (quota check)
(define-read-only (can-start-session (user-id principal))
  (match (map-get? user-quotas { user-id: user-id })
    quota-data
    (let ((current-day (get-current-day))
          (daily-usage (if (is-eq (get last-reset-day quota-data) current-day)
                          (get daily-usage quota-data)
                          u0)))
      (< daily-usage (get daily-limit quota-data))
    )
    true ;; No quota set, allow access
  )
)

;; Get available stations
(define-read-only (get-available-stations)
  (var-get total-stations) ;; Simplified - would need iteration in full implementation
)

;; Get total sessions count
(define-read-only (get-total-sessions)
  (var-get total-sessions)
)
