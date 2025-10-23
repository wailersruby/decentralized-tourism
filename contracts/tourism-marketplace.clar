;; tourism-marketplace
;; Lists tourism services, manages bookings, holds payments in escrow, and handles dispute resolution

;; Constants
(define-constant contract-owner tx-sender)
(define-constant err-owner-only (err u100))
(define-constant err-not-found (err u101))
(define-constant err-already-exists (err u102))
(define-constant err-invalid-amount (err u103))
(define-constant err-not-authorized (err u104))
(define-constant err-booking-closed (err u105))
(define-constant err-already-completed (err u106))
(define-constant err-invalid-status (err u107))
(define-constant err-service-inactive (err u108))
(define-constant err-date-conflict (err u109))
(define-constant err-invalid-rating (err u110))

;; Booking status constants
(define-constant status-pending u1)
(define-constant status-confirmed u2)
(define-constant status-completed u3)
(define-constant status-cancelled u4)
(define-constant status-disputed u5)

;; Service type constants
(define-constant type-accommodation u1)
(define-constant type-tour u2)
(define-constant type-experience u3)
(define-constant type-transport u4)

;; Data Variables
(define-data-var service-nonce uint u0)
(define-data-var booking-nonce uint u0)
(define-data-var dispute-nonce uint u0)
(define-data-var platform-fee-percentage uint u5)
(define-data-var total-bookings uint u0)
(define-data-var total-revenue uint u0)

;; Data Maps
(define-map services
    uint
    {
        provider: principal,
        name: (string-ascii 100),
        description: (string-ascii 500),
        service-type: uint,
        price-per-day: uint,
        location: (string-ascii 100),
        max-capacity: uint,
        active: bool,
        total-bookings: uint,
        rating-sum: uint,
        rating-count: uint,
        created-at: uint
    }
)

(define-map bookings
    uint
    {
        service-id: uint,
        traveler: principal,
        provider: principal,
        check-in: uint,
        check-out: uint,
        total-days: uint,
        total-price: uint,
        platform-fee: uint,
        status: uint,
        created-at: uint,
        completed-at: (optional uint)
    }
)

(define-map disputes
    uint
    {
        booking-id: uint,
        complainant: principal,
        reason: (string-ascii 500),
        resolved: bool,
        resolution: (optional (string-ascii 500)),
        filed-at: uint,
        resolved-at: (optional uint)
    }
)

(define-map reviews
    uint
    {
        booking-id: uint,
        service-id: uint,
        reviewer: principal,
        rating: uint,
        comment: (string-ascii 500),
        created-at: uint
    }
)

(define-map provider-services
    principal
    (list 500 uint)
)

(define-map traveler-bookings
    principal
    (list 1000 uint)
)

(define-map provider-stats
    principal
    {
        total-services: uint,
        total-completed: uint,
        total-earnings: uint,
        verified: bool
    }
)

;; Private Functions

(define-private (calculate-platform-fee (amount uint))
    (/ (* amount (var-get platform-fee-percentage)) u100)
)

(define-private (calculate-total-price (price-per-day uint) (days uint))
    (* price-per-day days)
)

(define-private (add-service-to-provider (provider principal) (service-id uint))
    (let
        (
            (current-services (default-to (list) (map-get? provider-services provider)))
        )
        (map-set provider-services provider (unwrap-panic (as-max-len? (append current-services service-id) u500)))
    )
)

(define-private (add-booking-to-traveler (traveler principal) (booking-id uint))
    (let
        (
            (current-bookings (default-to (list) (map-get? traveler-bookings traveler)))
        )
        (map-set traveler-bookings traveler (unwrap-panic (as-max-len? (append current-bookings booking-id) u1000)))
    )
)

(define-private (update-provider-stats-completion (provider principal) (earnings uint))
    (let
        (
            (stats (default-to 
                {total-services: u0, total-completed: u0, total-earnings: u0, verified: false}
                (map-get? provider-stats provider)
            ))
        )
        (map-set provider-stats provider {
            total-services: (get total-services stats),
            total-completed: (+ (get total-completed stats) u1),
            total-earnings: (+ (get total-earnings stats) earnings),
            verified: (get verified stats)
        })
    )
)

;; Public Functions

;; Create a new tourism service listing
(define-public (create-service (name (string-ascii 100)) (description (string-ascii 500))
                               (service-type uint) (price-per-day uint) 
                               (location (string-ascii 100)) (max-capacity uint))
    (let
        (
            (service-id (+ (var-get service-nonce) u1))
        )
        (asserts! (> price-per-day u0) err-invalid-amount)
        (asserts! (> max-capacity u0) err-invalid-amount)
        (asserts! (or (is-eq service-type type-accommodation)
                     (or (is-eq service-type type-tour)
                         (or (is-eq service-type type-experience)
                             (is-eq service-type type-transport)))) err-invalid-status)
        
        (map-set services service-id {
            provider: tx-sender,
            name: name,
            description: description,
            service-type: service-type,
            price-per-day: price-per-day,
            location: location,
            max-capacity: max-capacity,
            active: true,
            total-bookings: u0,
            rating-sum: u0,
            rating-count: u0,
            created-at: block-height
        })
        
        (add-service-to-provider tx-sender service-id)
        
        (let
            (
                (stats (default-to 
                    {total-services: u0, total-completed: u0, total-earnings: u0, verified: false}
                    (map-get? provider-stats tx-sender)
                ))
            )
            (map-set provider-stats tx-sender (merge stats {
                total-services: (+ (get total-services stats) u1)
            }))
        )
        
        (var-set service-nonce service-id)
        (ok service-id)
    )
)

;; Create a booking with escrow payment
(define-public (create-booking (service-id uint) (check-in uint) (check-out uint))
    (let
        (
            (service (unwrap! (map-get? services service-id) err-not-found))
            (booking-id (+ (var-get booking-nonce) u1))
            (total-days (- check-out check-in))
            (total-price (calculate-total-price (get price-per-day service) total-days))
            (platform-fee (calculate-platform-fee total-price))
            (total-payment (+ total-price platform-fee))
        )
        (asserts! (get active service) err-service-inactive)
        (asserts! (> total-days u0) err-invalid-amount)
        (asserts! (> check-in block-height) err-invalid-amount)
        
        (try! (stx-transfer? total-payment tx-sender (as-contract tx-sender)))
        
        (map-set bookings booking-id {
            service-id: service-id,
            traveler: tx-sender,
            provider: (get provider service),
            check-in: check-in,
            check-out: check-out,
            total-days: total-days,
            total-price: total-price,
            platform-fee: platform-fee,
            status: status-pending,
            created-at: block-height,
            completed-at: none
        })
        
        (add-booking-to-traveler tx-sender booking-id)
        (map-set services service-id (merge service {
            total-bookings: (+ (get total-bookings service) u1)
        }))
        
        (var-set booking-nonce booking-id)
        (var-set total-bookings (+ (var-get total-bookings) u1))
        
        (ok booking-id)
    )
)

;; Provider confirms booking
(define-public (confirm-booking (booking-id uint))
    (let
        (
            (booking (unwrap! (map-get? bookings booking-id) err-not-found))
        )
        (asserts! (is-eq tx-sender (get provider booking)) err-not-authorized)
        (asserts! (is-eq (get status booking) status-pending) err-invalid-status)
        
        (map-set bookings booking-id (merge booking {status: status-confirmed}))
        (ok true)
    )
)

;; Complete booking and release payment
(define-public (complete-booking (booking-id uint))
    (let
        (
            (booking (unwrap! (map-get? bookings booking-id) err-not-found))
            (net-payment (get total-price booking))
        )
        (asserts! (or (is-eq tx-sender (get traveler booking)) 
                     (is-eq tx-sender (get provider booking))) err-not-authorized)
        (asserts! (is-eq (get status booking) status-confirmed) err-invalid-status)
        (asserts! (>= block-height (get check-out booking)) err-invalid-status)
        
        (try! (as-contract (stx-transfer? net-payment tx-sender (get provider booking))))
        
        (map-set bookings booking-id (merge booking {
            status: status-completed,
            completed-at: (some block-height)
        }))
        
        (update-provider-stats-completion (get provider booking) net-payment)
        (var-set total-revenue (+ (var-get total-revenue) (get platform-fee booking)))
        
        (ok true)
    )
)

;; Cancel booking and refund
(define-public (cancel-booking (booking-id uint))
    (let
        (
            (booking (unwrap! (map-get? bookings booking-id) err-not-found))
            (refund-amount (+ (get total-price booking) (get platform-fee booking)))
        )
        (asserts! (is-eq tx-sender (get traveler booking)) err-not-authorized)
        (asserts! (or (is-eq (get status booking) status-pending)
                     (is-eq (get status booking) status-confirmed)) err-invalid-status)
        (asserts! (< block-height (get check-in booking)) err-invalid-status)
        
        (try! (as-contract (stx-transfer? refund-amount tx-sender (get traveler booking))))
        
        (map-set bookings booking-id (merge booking {status: status-cancelled}))
        (ok true)
    )
)

;; File a dispute
(define-public (file-dispute (booking-id uint) (reason (string-ascii 500)))
    (let
        (
            (booking (unwrap! (map-get? bookings booking-id) err-not-found))
            (dispute-id (+ (var-get dispute-nonce) u1))
        )
        (asserts! (or (is-eq tx-sender (get traveler booking))
                     (is-eq tx-sender (get provider booking))) err-not-authorized)
        (asserts! (is-eq (get status booking) status-confirmed) err-invalid-status)
        
        (map-set disputes dispute-id {
            booking-id: booking-id,
            complainant: tx-sender,
            reason: reason,
            resolved: false,
            resolution: none,
            filed-at: block-height,
            resolved-at: none
        })
        
        (map-set bookings booking-id (merge booking {status: status-disputed}))
        (var-set dispute-nonce dispute-id)
        
        (ok dispute-id)
    )
)

;; Add review for completed booking
(define-public (add-review (booking-id uint) (rating uint) (comment (string-ascii 500)))
    (let
        (
            (booking (unwrap! (map-get? bookings booking-id) err-not-found))
            (service (unwrap! (map-get? services (get service-id booking)) err-not-found))
        )
        (asserts! (is-eq tx-sender (get traveler booking)) err-not-authorized)
        (asserts! (is-eq (get status booking) status-completed) err-invalid-status)
        (asserts! (and (>= rating u1) (<= rating u5)) err-invalid-rating)
        
        (map-set reviews booking-id {
            booking-id: booking-id,
            service-id: (get service-id booking),
            reviewer: tx-sender,
            rating: rating,
            comment: comment,
            created-at: block-height
        })
        
        (map-set services (get service-id booking) (merge service {
            rating-sum: (+ (get rating-sum service) rating),
            rating-count: (+ (get rating-count service) u1)
        }))
        
        (ok true)
    )
)

;; Update service status
(define-public (update-service-status (service-id uint) (active bool))
    (let
        (
            (service (unwrap! (map-get? services service-id) err-not-found))
        )
        (asserts! (is-eq tx-sender (get provider service)) err-not-authorized)
        (ok (map-set services service-id (merge service {active: active})))
    )
)

;; Verify provider (admin only)
(define-public (verify-provider (provider principal))
    (let
        (
            (stats (default-to 
                {total-services: u0, total-completed: u0, total-earnings: u0, verified: false}
                (map-get? provider-stats provider)
            ))
        )
        (asserts! (is-eq tx-sender contract-owner) err-owner-only)
        (ok (map-set provider-stats provider (merge stats {verified: true})))
    )
)

;; Read-only Functions

(define-read-only (get-service (service-id uint))
    (ok (map-get? services service-id))
)

(define-read-only (get-booking (booking-id uint))
    (ok (map-get? bookings booking-id))
)

(define-read-only (get-dispute (dispute-id uint))
    (ok (map-get? disputes dispute-id))
)

(define-read-only (get-review (booking-id uint))
    (ok (map-get? reviews booking-id))
)

(define-read-only (get-provider-services (provider principal))
    (ok (map-get? provider-services provider))
)

(define-read-only (get-traveler-bookings (traveler principal))
    (ok (map-get? traveler-bookings traveler))
)

(define-read-only (get-provider-stats (provider principal))
    (ok (map-get? provider-stats provider))
)

(define-read-only (get-service-rating (service-id uint))
    (let
        (
            (service (unwrap! (map-get? services service-id) err-not-found))
        )
        (if (> (get rating-count service) u0)
            (ok (/ (get rating-sum service) (get rating-count service)))
            (ok u0)
        )
    )
)

(define-read-only (get-total-bookings)
    (ok (var-get total-bookings))
)

(define-read-only (get-total-revenue)
    (ok (var-get total-revenue))
)

(define-read-only (calculate-booking-cost (service-id uint) (days uint))
    (let
        (
            (service (unwrap! (map-get? services service-id) err-not-found))
            (total-price (calculate-total-price (get price-per-day service) days))
            (platform-fee (calculate-platform-fee total-price))
        )
        (ok (+ total-price platform-fee))
    )
)
