# CafeGO Order

> *"Your daily comfort brew"*

**CafeGO Order** is a single-shop mobile ordering and coffeehouse operations platform built with **Flutter**, **Firebase**, and **Cloudinary**.  
Developed for **Mobile Programming I** — **Section CS31A · Group 2** · Instructor: **Jayrek Tabasa**.

---

## Overview

Coffee shop service is time-sensitive. Traditional counter-only queues and unstructured messaging orders lead to rush-hour bottlenecks, drink customization mistakes, lost tickets, and zero visibility into stock or daily sales.

**CafeGO Order** connects **Customers**, **Baristas/Staff**, **Admins**, and **Drivers** through a single real-time Cloud Firestore state machine—so every customized drink, stock-out update, and delivery status syncs across devices in under 2 seconds.

---

## Key Features by Role

### Customer
- **Authentication & Verification:** Email/password sign-up with **6-digit SMTP OTP** email verification and **Google Sign-In**, backed by normalized single-account-per-email checks (`auth_lookup`).
- **Menu & Live Customization:** Category filtering, real-time search, live availability indicators (`Sold out`), and an interactive drink customizer (size, milk substitute, sugar level, ice preference, add-ons, and barista notes) with instant price updates.
- **Cart & Flexible Checkout:** Supports **Pickup** (with live prep ETA), **Dine-In** (with table selection), and **Delivery** (OpenStreetMap pin, **dynamic distance-based ETA** via OSRM road routing + deterministic fallback factoring in item count & branch kitchen queue, and Philippine `+63` Call Upon Arrival contact validation).
- **Payments:** Validated **Stripe Sandbox Card**, **PayMongo** (GCash, Maya), Pay-at-Counter, and Cash on Delivery (COD).
- **Tracking, Loyalty & Reorder:** Live delivery map with street-following polyline & **status-aware ETA countdown** (recalculates live from rider GPS to customer down to *"Arriving now"*), official digital **QR receipt**, **8-stamp loyalty card**, Favorites, stock-checked **1-tap reorder**, **1–5 star ratings**, and **3-second auto-dismissing** foreground notifications.

### Barista / Staff (Kitchen Display System)
- **Live FIFO Queue (KDS):** Incoming orders sorted oldest-first with elapsed preparation timers and full modifier breakdowns.
- **One-Tap Progression:** Advance tickets cleanly (`Received → Preparing → Ready → Completed`).
- **Cashier & Table Tools:** Built-in change calculator, Dine-In table release, and cancel-with-reason + refund handling.

### Admin Console
- **Paginated Orders Management:** Searchable, filterable order feed (`10 orders/page`) with responsive mobile/tablet layouts.
- **Catalog & Real-Time Inventory:** Add, edit, hide, or delete products with **100% Cloudinary-hosted** menu imagery (`cafego/menu`, 34 migrated assets), live stock `–/+` steppers (`Low (<5)` alerts), and one-tap **In Stock / Sold Out** switches.
- **Sales Analytics & Roles:** Daily order volume, gross revenue totals, payment method breakdown, and user role management.

### Driver / Courier
- **Automated Single-Driver Queue:** Ready delivery orders (`+₱45` delivery fee) appear automatically without manual admin assignment.
- **Live Route Tracking:** One-tap **Out for Delivery** pickup toggle, interactive OpenStreetMap tracker with travel-only remaining distance & ETA, **Advance Rider GPS**, optional live device GPS streaming, click-to-call customer, COD collection, and daily earnings summary.

---

## Order Lifecycle

```text
RECEIVED ──▶ PREPARING ──▶ READY ──▶ OUT_FOR_DELIVERY (Delivery) ──▶ COMPLETED
```

- **Cancellation Rule:** Customers may cancel while an order is `RECEIVED`; once preparation begins, only Staff/Admin may cancel with a recorded reason and refund workflow.
- **Atomic Stock Control:** Placing an order atomically decrements item stock in Firestore (auto-marking `Sold Out` at `0`); cancelling restores stock.

---

## Technology Stack

| Layer | Technologies |
| --- | --- |
| **App Framework** | Dart `3.5+` · Flutter (Material Design 3, Light & Espresso Dark themes) |
| **State & Routing** | `flutter_riverpod`, `go_router` (declarative role-based route guards) |
| **Cloud Backend** | Firebase Authentication, Cloud Firestore (+ Security Rules), Firebase Cloud Messaging (FCM) |
| **Image Hosting** | **Cloudinary** unsigned uploads (`cafego/menu`, 100% catalog imagery hosted on CDN) |
| **Payments** | `flutter_stripe` (Sandbox Card), PayMongo (GCash / Maya), Counter & COD |
| **Maps, Routing & ETA** | `flutter_map`, `latlong2`, `geolocator`, free **OSRM** road routing + `DeliveryEtaCalculator` deterministic fallback |
| **Utilities** | `qr_flutter`, `mailer`, `image_picker`, `flutter_local_notifications`, `shared_preferences` |
| **CI / CD & Testing** | GitHub Actions (`flutter analyze`, 310 Flutter tests + 8 Node migration tests, automated GitHub Pages deployment) |

---

## Project Structure

```text
lib/
├── backend/
│   ├── config/          # Firebase & admin config
│   ├── models/          # Immutable typed data models (UserProfile, MenuItem, CartLine, Order, AppNotification)
│   ├── repositories/    # Firestore & Cloudinary data access (Auth, Menu, Order, Cart, Notification, Reports)
│   └── services/        # DeliveryEtaCalculator, CloudinaryService, StripeService, PayMongoService, SmtpService, LocationService (OSRM), NotificationService
├── core/                # Shared constants, failures, currency & PH (+63) formatters
└── frontend/
    ├── features/        # Role-organized UI (auth, menu, cart, checkout, orders, profile, notifications, staff, admin, driver)
    ├── navigation/      # GoRouter configuration & role-based redirect guards
    ├── theme/           # CafeGO Warm Coffee & Espresso design tokens
    └── widgets/         # Reusable components (ItemCard, LiveOrderMap, StripePaymentSheet, MainShell)
```

### Firestore Collections
- `users/{uid}` — Profile, RBAC role (`customer` | `staff` | `admin` | `driver`), favorites, loyalty stamps, saved addresses.
- `auth_lookup/{emailLower}` — Non-PII provider lookup enforcing single-account-per-email across Google & manual login.
- `menu/{itemId}` — Catalog items, option price deltas, Cloudinary `imageUrl`, `stock`, `isAvailable`, `isHidden`.
- `orders/{orderId}` — Frozen order snapshot, totals, fulfillment type, payment status, live status, dynamic ETA snapshot (`estimatedDistanceKm`, `estimatedPrepMinutes`, `estimatedTravelMinutes`, `estimatedTotalMinutes`, `estimatedDeliveryAt`), and live rider GPS coordinates.
- `notifications/{notificationId}` — Role-scoped order, cancellation, and refund alerts.
- `sales/{yyyy-MM-dd}` & `ratings/{orderId}` — Daily revenue summaries and 1–5 star customer feedback.

---

## Scope, Boundaries & Intentional Limitations

- **Single-Brand & Fixed Cebu Branches:** Built for CafeGO operations with 4 pre-configured Cebu City branches (`IT Park`, `Ayala Center Cebu`, `Fuente Osmeña`, `SM Seaside`) and nearest-branch auto-selection at checkout; multi-merchant marketplace routing and dynamic branch-management CRUD are out of scope.
- **Sandbox Payments & No Physical POS:** Supports Stripe Sandbox Card, PayMongo (GCash/Maya), Pay-at-Counter, and COD in academic test mode without live bank settlement or physical EMV card-swipe POS hardware.
- **In-House Single-Driver Dispatch & Estimated Routing (No Paid Live-Traffic API):** Uses CafeGO's integrated single-driver workspace rather than third-party courier APIs (GrabExpress/Lalamove) or multi-rider batch optimization. Dynamic ETA uses free **OpenStreetMap OSRM** road routing (with a deterministic `1.35×` Haversine / `22 km/h` fallback) and intentionally omits paid live traffic congestion APIs (e.g., Google Maps Traffic) and weather delay feeds.
- **Fixed Business Rule Constants:** Delivery fee tiers (`₱45` base up to `2 km`, `+₱10/km`, free `>= ₱500`), loyalty goal (`8 stamps` = `₱140` off), driver commission summary, dine-in table list (`Open Seating`, `Table 1–6`, `Bar Counter`, `Al Fresco`), and ETA prep weights (`5 min` base, `+2 min`/item, `+2 min`/queue order) are modeled as deterministic constants rather than a runtime ERP/pricing-rules builder.
- **Firebase Spark (Free Tier) & Online Sync Requirement:** Engineered for zero-cost Firebase Spark hosting (Cloudinary unsigned CDN + Gmail SMTP instead of paid Blaze Cloud Functions/Storage). Active internet connectivity is required for real-time inventory accuracy, geocoding, and routing; offline order queueing is intentionally disabled to prevent overselling.

---

## Getting Started

### Prerequisites
- Flutter SDK (`>= 3.5.0`)
- A configured Firebase project (Authentication, Cloud Firestore, FCM)
- A free [Cloudinary](https://cloudinary.com/) account with an unsigned upload preset for product photos

### 1. Configure Environment Variables
Copy the template and fill in your credentials (never commit `.env`):

```bash
cp .env.example .env
```

Key variables in `.env`:
- **Cloudinary:** `CLOUDINARY_CLOUD_NAME`, `CLOUDINARY_UPLOAD_PRESET`, `CLOUDINARY_FOLDER=cafego`
- **SMTP (OTP & Receipts):** `SMTP_HOST`, `SMTP_PORT`, `SMTP_SSL`, `SMTP_USERNAME`, `SMTP_PASSWORD`, `SMTP_SENDER_EMAIL`
- **Payments:** `STRIPE_PUBLIC_KEY`, `STRIPE_SECRET_KEY` (and optional `PAYMONGO_*` keys)

### 2. Install Dependencies & Run

```bash
flutter pub get
flutter run --dart-define-from-file=.env
```

> **Android Note:** `android/app/build.gradle.kts` automatically injects SMTP, Stripe, and Cloudinary settings from `.env` into `BuildConfig` via platform channels, so Android builds work seamlessly even when launched with plain `flutter run`.

### 3. Build & Deploy Web (GitHub Pages)
Pushes to `main` automatically run `.github/workflows/deploy.yml` to analyze, test, build Flutter Web with repository secrets (`STRIPE_*`, `PAYMONGO_*`, `CLOUDINARY_CLOUD_NAME`, `CLOUDINARY_UPLOAD_PRESET`), and publish to `docs/`.

---

## Documentation

- Full project documentation: [`docs/CafeGO_Order_PreFinal_Documentation.docx`](docs/CafeGO_Order_PreFinal_Documentation.docx)

---

## Team — Group 2 (CS31A)

| Member | Role | Focus Areas |
| --- | --- | --- |
| **Glenn Mykhel Gulfan** | Project Lead & Backend Engineer | Architecture, Firebase & Firestore Security Rules, Order State Machine, Payments, Cloudinary & CI/CD |
| **Ranela Esgana** | Auth, Security & Profile Lead | Sign-Up, Login, 6-Digit OTP Verification, User Profiles, Saved Addresses & Favorites |
| **Sean Cole Calixton** | Customer UI/UX Specialist | Menu Catalog, Drink Customization Sheet, Cart, Checkout UX, Tracking Stepper & Theme |
| **Jayshan Godornes** | Admin, Staff KDS & Documentation Lead | Kitchen Display Queue (KDS), Admin Catalog, Inventory Controls, Daily Sales Analytics & Documentation |
