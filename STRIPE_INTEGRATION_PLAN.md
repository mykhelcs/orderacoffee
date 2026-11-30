# CafeGO Stripe Payment Integration Plan

**Version**: 2.0  
**Date**: November 10, 2026  
**Status**: Planning Phase (Ready for Implementation)  
**Scope**: Replace PayMongo with Stripe (Card, Apple Pay, Google Pay, PayPal) + Cash payment flow  
**Total Effort**: ~12-16 hours (5-7 hours backend + 5-9 hours frontend)

---

## Table of Contents

1. [Overview & Requirements](#overview--requirements)
2. [Architecture](#architecture)
3. [Implementation Phases](#implementation-phases)
4. [Detailed Task Breakdown](#detailed-task-breakdown)
5. [Database Schema Changes](#database-schema-changes)
6. [Environment Configuration](#environment-configuration)
7. [Testing Strategy](#testing-strategy)
8. [Deployment Checklist](#deployment-checklist)
9. [Rollback Plan](#rollback-plan)
10. [Task Summary & Effort Estimation](#task-summary--effort-estimation)
11. [Success Criteria](#success-criteria)
12. [Post-Implementation](#post-implementation)

---

## Overview & Requirements

### Current State

- **Payment Methods**: Cash, Counter, GCash (PayMongo), Maya (PayMongo), Card (PayMongo)
- **Payment Flow**: PayMongo checkout sessions with client verification every 3 seconds
- **Backend**: Firebase Cloud Functions (optional) + direct Firestore writes with fallback
- **Storage**: PayMongo session/payment IDs in Firestore orders collection

### Desired State

- **Payment Methods**: Cash + Stripe (Card, Apple Pay, Google Pay, PayPal)
- **Payment Flow**:
  - **Cash**: Staff marks paid at counter (unchanged)
  - **Stripe**: Server-side payment processing via Stripe API (most secure)
- **Backend**: Firebase Cloud Functions for Stripe payment intents + webhooks
- **Storage**: Stripe payment intent IDs in Firestore orders collection

### Why Server-Side Processing?

✅ **PCI Compliance**: Secret key never exposed to frontend  
✅ **Security**: Token generation on backend only  
✅ **Webhook Support**: Automatic payment confirmation via webhooks  
✅ **Idempotency**: Prevent duplicate charges  
✅ **Offline Resilience**: Local fallback order creation still works

### Removed Payment Methods

❌ GCash (PayMongo)  
❌ Maya (PayMongo)  
❌ Counter (Pay at Counter)  

*Note: Counter can be re-added if needed; removing for MVP simplicity*

---

## Architecture

### High-Level Flow

```
┌─────────────────────────────────────────────────────────────┐
│ CUSTOMER APP (Flutter)                                       │
├─────────────────────────────────────────────────────────────┤
│ 1. Select Pickup/Delivery                                    │
│ 2. Choose payment: Cash OR Stripe Card                       │
│ 3. Submit order                                              │
└──────────────────┬──────────────────────────────────────────┘
                   │
         ┌─────────▼─────────┐
         │ CASH PAYMENT?     │
         └────┬──────────┬───┘
              │ YES      │ NO (Stripe)
    ┌─────────▼──────┐  │
    │ Order Status:  │  │
    │ 'unpaid'       │  │
    │ (staff confirms│  │
    │  later)        │  │
    └────────────────┘  │
                        │
                ┌───────▼──────────────────────────┐
                │ Create Stripe Payment Intent      │
                │ via Cloud Function endpoint       │
                │ Receives: orderId, amount, etc.   │
                │ Returns: clientSecret            │
                └───────┬──────────────────────────┘
                        │
                        │ (Backend: placeOrder Cloud Function)
                        │ 1. Validate order
                        │ 2. Create Stripe payment intent
                        │ 3. Save intent ID to order
                        │ 4. Return clientSecret + order status
                        │
                ┌───────▼──────────────────────────┐
                │ Stripe Checkout (Hosted Page)    │
                │ [Card, Apple Pay, Google Pay,    │
                │  PayPal via Stripe]              │
                │ Returns: payment succeeded/failed│
                └───────┬──────────────────────────┘
                        │
         ┌──────────────┴──────────────┐
         │ Payment outcome             │
         └────┬──────────────────┬─────┘
              │ SUCCESS          │ FAILED
              │                  │
      ┌───────▼────────┐  ┌──────▼──────────┐
      │ Webhook fired: │  │ User redirected │
      │ payment_intent│  │ to retry/cancel  │
      │ .succeeded    │  │ order            │
      │               │  └─────────────────┘
      │ Order status: │
      │ 'paid'        │
      └───────────────┘
```

### Component Diagram

```
┌──────────────────────────────────────────────────────────────┐
│ FIREBASE BACKEND                                              │
├──────────────────────────────────────────────────────────────┤
│                                                                │
│ ┌─ Cloud Functions ─────────────────────────────────────┐   │
│ │                                                        │   │
│ │  POST /placeOrder (new Stripe-aware version)         │   │
│ │  ├─ Validate cart + user                             │   │
│ │  ├─ Create Stripe payment intent (if !cash)          │   │
│ │  ├─ Save order to Firestore                          │   │
│ │  └─ Return { order, clientSecret, paymentStatus }   │   │
│ │                                                        │   │
│ │  POST /stripe-webhook (new)                          │   │
│ │  ├─ Verify webhook signature (using STRIPE_ENDPOINT │   │
│ │  │   SECRET from env)                                │   │
│ │  ├─ Handle payment_intent.succeeded events           │   │
│ │  ├─ Update order paymentStatus → 'paid'              │   │
│ │  └─ Trigger fulfillment workflow                     │   │
│ │                                                        │   │
│ │  GET /verify-payment (existing, enhanced)            │   │
│ │  ├─ Retrieve payment intent from Stripe              │   │
│ │  └─ Return current status                            │   │
│ │                                                        │   │
│ └────────────────────────────────────────────────────────┘   │
│                                                                │
│ ┌─ Firestore ───────────────────────────────────────────┐   │
│ │                                                        │   │
│ │ orders/{id}                                            │   │
│ │ ├─ payment: 'cash' | 'stripe'                        │   │
│ │ ├─ paymentStatus: 'unpaid' | 'pending' | 'paid' |   │   │
│ │ │  'failed' | 'refunded'                             │   │
│ │ ├─ stripePaymentIntentId: string (new)              │   │
│ │ ├─ stripePaymentMethodId: string (new, optional)    │   │
│ │ ├─ paymentHandledBy: uid (staff, for cash only)     │   │
│ │ ├─ paymentHandledAt: timestamp                       │   │
│ │ └─ [all existing order fields]                       │   │
│ │                                                        │   │
│ └────────────────────────────────────────────────────────┘   │
│                                                                │
│ ┌─ Environment Variables ───────────────────────────────┐   │
│ │                                                        │   │
│ │ STRIPE_SECRET_KEY=sk_test_...                         │   │
│ │ STRIPE_ENDPOINT_SECRET=whsec_test_...  (new)         │   │
│ │ STRIPE_WEBHOOK_PATH=/stripe-webhook                  │   │
│ │                                                        │   │
│ └────────────────────────────────────────────────────────┘   │
└──────────────────────────────────────────────────────────────┘

┌──────────────────────────────────────────────────────────────┐
│ FLUTTER APP (Web + Mobile)                                    │
├──────────────────────────────────────────────────────────────┤
│                                                                │
│ ┌─ Checkout Screen (Modified) ──────────────────────────┐   │
│ │                                                        │   │
│ │ Payment method selection:                             │   │
│ │ ├─ [Cash]        (staff confirms later)              │   │
│ │ └─ [Stripe Card] (Hosted Checkout)                   │   │
│ │                                                        │   │
│ │ For Stripe: "Pay with Stripe" button                 │   │
│ │ ├─ Calls: ref.read(ordersProvider).                 │   │
│ │ │  createStripeCheckout(cartItems)                  │   │
│ │ │  → Cloud Function /placeOrder                     │   │
│ │ │  ← Returns { order, clientSecret }                │   │
│ │ ├─ Opens: Stripe Checkout modal                      │   │
│ │ │  (Stripe.js loads Checkout form)                  │   │
│ │ ├─ Waits for payment completion                      │   │
│ │ └─ Redirects to order confirmation                   │   │
│ │                                                        │   │
│ └────────────────────────────────────────────────────────┘   │
│                                                                │
│ ┌─ Env Config (.env) ───────────────────────────────────┐   │
│ │                                                        │   │
│ │ STRIPE_PUBLIC_KEY=pk_test_...                         │   │
│ │                                                        │   │
│ └────────────────────────────────────────────────────────┘   │
└──────────────────────────────────────────────────────────────┘

┌──────────────────────────────────────────────────────────────┐
│ STRIPE PLATFORM                                               │
├──────────────────────────────────────────────────────────────┤
│                                                                │
│ ┌─ Stripe API ──────────────────────────────────────────┐   │
│ │                                                        │   │
│ │ POST /v1/payment_intents (from CF)                   │   │
│ │ ├─ amount, currency (PHP), customer info            │   │
│ │ ├─ automatic_payment_methods: { enabled: true }     │   │
│ │ └─ return: { id, client_secret, status }            │   │
│ │                                                        │   │
│ │ GET /v1/payment_intents/{id} (verification)         │   │
│ │ └─ return: { status: 'succeeded' | 'pending' |     │   │
│ │   'requires_action' | 'failed' }                     │   │
│ │                                                        │   │
│ │ POST /v1/webhooks (async events)                     │   │
│ │ ├─ payment_intent.succeeded                          │   │
│ │ ├─ payment_intent.payment_failed                     │   │
│ │ └─ payment_intent.canceled                           │   │
│ │                                                        │   │
│ └────────────────────────────────────────────────────────┘   │
│                                                                │
│ ┌─ Supported Payment Methods ───────────────────────────┐   │
│ │                                                        │   │
│ │ ✅ Card (Visa, Mastercard, Amex)                     │   │
│ │ ✅ Apple Pay                                          │   │
│ │ ✅ Google Pay                                         │   │
│ │ ✅ PayPal (via Stripe)                               │   │
│ │ ✅ Alipay, WeChat Pay (optional for future)          │   │
│ │                                                        │   │
│ └────────────────────────────────────────────────────────┘   │
└──────────────────────────────────────────────────────────────┘
```

---

## Implementation Phases

### Phase 1: Backend Setup (5-6 hours)

- Create Stripe SDK initialization in Cloud Functions
- Implement `/placeOrder` Cloud Function (Stripe-aware)
- Implement `/stripe-webhook` Cloud Function for async payment confirmation
- Update Firestore order schema with Stripe fields
- Set up webhook signing verification

### Phase 2: Frontend UX (4.5 hours)

- Update checkout payment method UI (remove GCash/Maya, add Stripe)
- Modify checkout flow to integrate Stripe Checkout
- Handle Stripe payment success/failure redirect
- Add Stripe.js script loading for web platform

### Phase 3: Order Model & Repositories (1.5 hours)

- Update Order model to include Stripe payment fields
- Modify `placeOrder` repository method
- Add Stripe payment verification endpoint

### Phase 4: Testing & Integration (3 hours)

- Test Stripe webhook delivery locally (Stripe CLI)
- End-to-end payment flow testing
- Handle edge cases (network failures, timeouts, refunds)
- UI testing on web and mobile

---

## Detailed Task Breakdown

### PHASE 1: BACKEND SETUP

#### Task 1.1: Create Stripe SDK in Cloud Functions (1 hour)

**Objective**: Initialize Stripe SDK in Firebase Cloud Functions and create helper functions.

**File**: `functions/src/services/stripe-service.ts` (create new)

```typescript
import Stripe from 'stripe';

const stripe = new Stripe(process.env.STRIPE_SECRET_KEY || '', {
  apiVersion: '2024-11-20',
});

export interface CreatePaymentIntentOptions {
  amount: number; // in smallest unit (cents for USD, pesos for PHP)
  currency: string; // 'php' for Philippine Peso
  customerId?: string;
  orderId: string;
  description: string;
  metadata?: Record<string, string>;
}

export async function createPaymentIntent(
  options: CreatePaymentIntentOptions
): Promise<Stripe.PaymentIntent> {
  const {
    amount,
    currency,
    customerId,
    orderId,
    description,
    metadata = {},
  } = options;

  const intent = await stripe.paymentIntents.create({
    amount,
    currency,
    automatic_payment_methods: {
      enabled: true,
    },
    customer: customerId,
    description,
    metadata: {
      orderId,
      ...metadata,
    },
  });

  return intent;
}

export async function getPaymentIntent(
  intentId: string
): Promise<Stripe.PaymentIntent> {
  return await stripe.paymentIntents.retrieve(intentId);
}

export async function cancelPaymentIntent(
  intentId: string,
  cancellationReason?: string
): Promise<Stripe.PaymentIntent> {
  return await stripe.paymentIntents.cancel(intentId, {
    cancellation_reason: (cancellationReason as any) || 'requested_by_customer',
  });
}

export async function refundPaymentIntent(
  intentId: string
): Promise<Stripe.Refund> {
  return await stripe.refunds.create({
    payment_intent: intentId,
  });
}

export function constructWebhookEvent(
  body: string | Buffer,
  sig: string,
  secret: string
): Stripe.Event {
  return stripe.webhooks.constructEvent(body, sig, secret);
}

export const stripeClient = stripe;
```

**Testing**:
- ✅ Stripe SDK initializes without error
- ✅ Payment intents can be created with test API key
- ✅ Webhook signature verification works

---

#### Task 1.2: Implement `/placeOrder` Cloud Function (Stripe-Aware) (1.5 hours)

**Objective**: Modify existing placeOrder Cloud Function to support Stripe payment intents.

**Current Implementation Location**: Firebase Cloud Functions (not in repo, deployed separately)

**File**: `functions/src/handlers/placeOrder.ts` (modify existing or create new version)

```typescript
import * as functions from 'firebase-functions';
import * as admin from 'firebase-admin';
import {
  createPaymentIntent,
  CreatePaymentIntentOptions,
} from '../services/stripe-service';

interface PlaceOrderRequest {
  cartItems: Array<{
    id: string;
    name: string;
    quantity: number;
    price: number;
  }>;
  orderType: 'pickup' | 'delivery' | 'dine-in';
  pickupSubChoice?: 'to-go' | 'dine-in'; // for pickup orders
  paymentMethod: 'cash' | 'stripe';
  deliveryAddress?: string;
  deliveryCoords?: { lat: number; lng: number };
  pickupTime?: string;
  branch?: string;
  orderNote?: string;
  customerId: string;
  customerEmail: string;
  customerPhone?: string;
}

interface PlaceOrderResponse {
  success: boolean;
  order?: any;
  clientSecret?: string; // For Stripe payment confirmation
  error?: string;
  paymentIntentId?: string;
}

export const placeOrder = functions.https.onCall(
  async (data: PlaceOrderRequest, context) => {
    const response: PlaceOrderResponse = { success: false };

    try {
      // 1. Validate authentication
      if (!context.auth) {
        throw new Error('User not authenticated');
      }

      const userId = context.auth.uid;
      if (userId !== data.customerId) {
        throw new Error('User ID mismatch');
      }

      // 2. Validate cart items
      if (!data.cartItems || data.cartItems.length === 0) {
        throw new Error('Cart is empty');
      }

      // 3. Calculate total
      const subtotal = data.cartItems.reduce(
        (sum, item) => sum + item.price * item.quantity,
        0
      );
      const deliveryFee = data.orderType === 'delivery' ? 50 : 0; // PHP 50 delivery
      const total = subtotal + deliveryFee;

      // 4. Create order document
      const db = admin.firestore();
      const orderRef = db.collection('orders').doc();
      const orderId = orderRef.id;

      const orderData = {
        id: orderId,
        customerId: userId,
        customerEmail: data.customerEmail,
        customerPhone: data.customerPhone || '',
        orderType: data.orderType,
        pickupSubChoice: data.pickupSubChoice || 'to-go',
        paymentMethod: data.paymentMethod,
        paymentStatus: 'unpaid', // Will be updated by webhook
        cartItems: data.cartItems,
        subtotal,
        deliveryFee,
        total,
        status: 'received',
        orderNote: data.orderNote || '',
        createdAt: admin.firestore.FieldValue.serverTimestamp(),
        updatedAt: admin.firestore.FieldValue.serverTimestamp(),
      };

      // 5. If Stripe payment: create payment intent
      if (data.paymentMethod === 'stripe') {
        const intentOptions: CreatePaymentIntentOptions = {
          amount: Math.round(total * 100), // Convert to smallest unit (sentimos)
          currency: 'php',
          orderId,
          description: `CafeGO Order #${orderId} - ${data.cartItems
            .map((i) => i.name)
            .join(', ')}`,
          metadata: {
            orderType: data.orderType,
            customerId: userId,
            customerEmail: data.customerEmail,
          },
        };

        const paymentIntent = await createPaymentIntent(intentOptions);

        orderData.stripePaymentIntentId = paymentIntent.id;
        orderData.paymentStatus = 'pending'; // Awaiting payment confirmation
      }

      // 6. Write order to Firestore
      await orderRef.set(orderData);

      // 7. Update user's orders list (optional, for quick lookup)
      const userRef = db.collection('users').doc(userId);
      await userRef.update({
        lastOrderId: orderId,
        lastOrderAt: admin.firestore.FieldValue.serverTimestamp(),
      });

      response.success = true;
      response.order = { id: orderId, ...orderData };

      // 8. Return client secret for Stripe payment
      if (data.paymentMethod === 'stripe') {
        const paymentIntent = await stripe.paymentIntents.retrieve(
          orderData.stripePaymentIntentId
        );
        response.clientSecret = paymentIntent.client_secret;
        response.paymentIntentId = paymentIntent.id;
      }

      return response;
    } catch (error) {
      console.error('placeOrder error:', error);
      response.error = error.message || 'Failed to place order';
      return response;
    }
  }
);
```

**Integration Points**:
- Receives: cart, order type, payment method, customer info
- Calls: `createPaymentIntent()` from stripe-service.ts (if Stripe)
- Writes: Order doc to Firestore with payment intent ID
- Returns: { order, clientSecret } for frontend to handle payment

**Testing**:
- ✅ Cloud Function callable from Flutter app
- ✅ Order created in Firestore
- ✅ Stripe payment intent created (if payment='stripe')
- ✅ clientSecret returned for frontend

---

#### Task 1.3: Implement `/stripe-webhook` Cloud Function (1.5 hours)

**Objective**: Listen for Stripe webhook events and update order payment status.

**File**: `functions/src/handlers/stripeWebhook.ts` (create new)

```typescript
import * as functions from 'firebase-functions';
import * as admin from 'firebase-admin';
import { constructWebhookEvent } from '../services/stripe-service';

export const stripeWebhook = functions.https.onRequest(async (req, res) => {
  // Only accept POST
  if (req.method !== 'POST') {
    res.status(405).send('Method Not Allowed');
    return;
  }

  try {
    // 1. Verify webhook signature
    const sig = req.headers['stripe-signature'] as string;
    if (!sig) {
      res.status(400).send('Missing stripe-signature header');
      return;
    }

    const webhookSecret = process.env.STRIPE_ENDPOINT_SECRET;
    if (!webhookSecret) {
      console.error('STRIPE_ENDPOINT_SECRET not configured');
      res.status(500).send('Webhook secret not configured');
      return;
    }

    let event: any;
    try {
      event = constructWebhookEvent(req.rawBody, sig, webhookSecret);
    } catch (err) {
      console.error('Webhook signature verification failed:', err);
      res.status(400).send('Webhook signature verification failed');
      return;
    }

    // 2. Handle specific event types
    const db = admin.firestore();

    if (event.type === 'payment_intent.succeeded') {
      const paymentIntent = event.data.object;
      const orderId = paymentIntent.metadata.orderId;

      if (!orderId) {
        console.warn('Payment intent without orderId:', paymentIntent.id);
        res.status(200).send('OK'); // Still return 200 to prevent retry
        return;
      }

      // Update order status to 'paid'
      const orderRef = db.collection('orders').doc(orderId);
      await orderRef.update({
        paymentStatus: 'paid',
        stripePaymentId: paymentIntent.id,
        paidAt: admin.firestore.FieldValue.serverTimestamp(),
        updatedAt: admin.firestore.FieldValue.serverTimestamp(),
      });

      console.log(`Order ${orderId} marked as paid via Stripe`);

      // Optional: Trigger fulfillment workflow (e.g., notify staff via Cloud Messaging)
      // This would be implemented in a separate function

    } else if (event.type === 'payment_intent.payment_failed') {
      const paymentIntent = event.data.object;
      const orderId = paymentIntent.metadata.orderId;

      if (!orderId) {
        res.status(200).send('OK');
        return;
      }

      // Update order status to 'failed'
      const orderRef = db.collection('orders').doc(orderId);
      await orderRef.update({
        paymentStatus: 'failed',
        stripePaymentFailureReason: paymentIntent.last_payment_error?.message,
        updatedAt: admin.firestore.FieldValue.serverTimestamp(),
      });

      console.log(`Order ${orderId} payment failed`);

    } else if (event.type === 'payment_intent.canceled') {
      const paymentIntent = event.data.object;
      const orderId = paymentIntent.metadata.orderId;

      if (!orderId) {
        res.status(200).send('OK');
        return;
      }

      // Update order status to 'cancelled'
      const orderRef = db.collection('orders').doc(orderId);
      await orderRef.update({
        paymentStatus: 'cancelled',
        updatedAt: admin.firestore.FieldValue.serverTimestamp(),
      });

      console.log(`Order ${orderId} payment cancelled`);

    } else {
      console.log(`Unhandled event type: ${event.type}`);
    }

    // Always return 200 OK to Stripe
    res.status(200).send('OK');

  } catch (error) {
    console.error('Webhook handler error:', error);
    res.status(500).send('Internal Server Error');
  }
});
```

**Webhook Deployment**:
- Deploy as HTTPS function at: `https://[REGION]-[PROJECT].cloudfunctions.net/stripeWebhook`
- Register webhook in Stripe Dashboard:
  - Settings > Webhooks
  - Endpoint URL: `https://[REGION]-[PROJECT].cloudfunctions.net/stripeWebhook`
  - Events to listen: `payment_intent.succeeded`, `payment_intent.payment_failed`, `payment_intent.canceled`
  - Signing secret: `whsec_...` (copy to `STRIPE_ENDPOINT_SECRET` in Cloud Functions env vars)

**Testing**:
- ✅ Stripe CLI can send test webhook events
- ✅ Webhook handler verifies signature correctly
- ✅ Order payment status updates on success event
- ✅ Idempotency: processing same event twice doesn't cause issues

---

#### Task 1.4: Update Firestore Schema & Security Rules (45 minutes)

**Objective**: Add Stripe payment fields to Order model and update security rules.

**File**: `firestore.rules` (update)

```firestore
// Existing rules (keep intact) + additions:

service cloud.firestore {
  match /databases/{database}/documents {

    // Orders collection
    match /orders/{orderId} {
      // Allow customer to create order
      allow create: if request.auth.uid == request.resource.data.customerId;
      
      // Allow customer to read own orders
      allow read: if request.auth.uid == resource.data.customerId;
      
      // Allow staff/admin to read all orders
      allow read: if isStaff() || isAdmin();
      
      // Allow customer to update payment status (for cash confirmation)
      allow update: if request.auth.uid == resource.data.customerId
                    && (request.resource.data.paymentStatus == 'paid' 
                        || request.resource.data.paymentHandledBy == null);
      
      // Allow staff/admin to update payment/order status
      allow update: if isStaff() || isAdmin();
    }

    // Helper functions
    function isStaff() {
      return get(/databases/$(database)/documents/users/$(request.auth.uid)).data.role == 'staff';
    }

    function isAdmin() {
      return get(/databases/$(database)/documents/users/$(request.auth.uid)).data.role == 'admin';
    }

  }
}
```

**Order Model Update**: Add these fields to `Order` Firestore documents:

```json
{
  "id": "order_123",
  "customerId": "user_123",
  "payment": "stripe",
  "paymentStatus": "paid",
  "stripePaymentIntentId": "pi_1234567890abcdef",
  "stripePaymentId": "ch_1234567890abcdef",
  "stripePaymentFailureReason": null,
  "stripePaymentMethodId": "pm_1234567890abcdef",
  "paymentHandledBy": null,
  "paymentHandledAt": null,
  "paidAt": "2024-11-10T15:30:00Z",
  "createdAt": "2024-11-10T15:00:00Z",
  "updatedAt": "2024-11-10T15:30:00Z"
}
```

**Testing**:
- ✅ Firestore rules updated without errors
- ✅ Customer can create orders
- ✅ Staff/admin can update payment status
- ✅ Customer can read own orders only

---

#### Task 1.5: Environment Variable Setup (30 minutes)

**Objective**: Configure Stripe API keys in Firebase Cloud Functions.

**File**: `.env` (update with Stripe keys)

```env
# Stripe Payment Gateway
STRIPE_PUBLIC_KEY=pk_test_51UhEx5BSWIXCkxCth36JBfsRsJJRfhWSPGqa1zph67YKV9TWFNM5mRhXMbjuZDWzRxIvvLTGoH2rxs0GUIe79oac00UW1zDgby
STRIPE_SECRET_KEY=sk_test_[YOUR_NEW_ROTATED_SECRET_KEY]
STRIPE_ENDPOINT_SECRET=whsec_test_[YOUR_WEBHOOK_SECRET]
```

**File**: Firebase Console > Cloud Functions > Environment Variables

```env
STRIPE_SECRET_KEY=sk_test_...
STRIPE_ENDPOINT_SECRET=whsec_test_...
```

**How to Get Webhook Secret**:
1. Go to Stripe Dashboard > Developers > Webhooks
2. Click "Add endpoint"
3. URL: `https://[REGION]-[PROJECT].cloudfunctions.net/stripeWebhook`
4. Events: `payment_intent.succeeded`, `payment_intent.payment_failed`, `payment_intent.canceled`
5. Click "Add endpoint"
6. Copy the "Signing secret" (starts with `whsec_`) → paste into Cloud Functions env vars

**Testing**:
- ✅ Cloud Functions can read STRIPE_SECRET_KEY
- ✅ Webhook handler can read STRIPE_ENDPOINT_SECRET
- ✅ Payment intents are created successfully

---

### PHASE 2: FRONTEND UX (4.5 hours)

#### Task 2.1: Update Order Model with Stripe Fields (30 minutes)

**Objective**: Add Stripe payment fields to Flutter Order model.

**File**: `lib/backend/models/order.dart` (modify)

**Changes**:
- Add `stripePaymentIntentId: String?` field
- Add `stripePaymentId: String?` field
- Add `stripePaymentMethodId: String?` field
- Remove `paymongoCheckoutId`, `paymongoCheckoutUrl`, `paymongoPaymentId` fields
- Keep `paymentStatus` enum (reuse for both PayMongo and Stripe)

```dart
class Order {
  final String id;
  final String customerId;
  final PaymentMethod payment;
  final PaymentStatus paymentStatus;
  
  // Stripe fields (new)
  final String? stripePaymentIntentId;
  final String? stripePaymentId;
  final String? stripePaymentMethodId;
  
  // PayMongo fields (deprecated, can be removed in future)
  // final String? paymongoCheckoutId;
  // final String? paymongoCheckoutUrl;
  // final String? paymongoPaymentId;
  
  // Existing fields
  final String? paymentHandledBy;
  final DateTime? paymentHandledAt;
  final DateTime? paidAt;
  
  // ... rest of fields
}
```

**Testing**:
- ✅ Order model compiles without errors
- ✅ Serialization (fromMap/toMap) works for Stripe fields
- ✅ Backward compatibility: existing orders still deserialize

---

#### Task 2.2: Update PaymentMethod Enum (30 minutes)

**Objective**: Remove PayMongo methods (GCash, Maya), keep only Cash and add Stripe.

**File**: `lib/backend/models/order.dart` (modify PaymentMethod enum)

**Current**:
```dart
enum PaymentMethod {
  cash('Cash', 'cash'),
  counter('Pay at counter', 'counter'),
  gcash('GCash', 'gcash'),
  maya('Maya', 'maya'),
  card('Card', 'card'),
}
```

**New**:
```dart
enum PaymentMethod {
  cash('Cash', 'cash'),
  stripe('Card', 'stripe'), // Replaces card, maya, gcash
}

extension PaymentMethodExtension on PaymentMethod {
  String get label {
    switch (this) {
      case PaymentMethod.cash:
        return 'Cash';
      case PaymentMethod.stripe:
        return 'Card (Stripe)';
    }
  }

  String get value {
    switch (this) {
      case PaymentMethod.cash:
        return 'cash';
      case PaymentMethod.stripe:
        return 'stripe';
    }
  }

  bool get isOnlinePayment {
    return this == PaymentMethod.stripe;
  }
}
```

**Testing**:
- ✅ Enum has only 2 values (cash, stripe)
- ✅ Label extensions work
- ✅ Serialization/deserialization works
- ✅ Existing code doesn't reference removed methods (search for 'gcash', 'maya', 'counter')

---

#### Task 2.3: Update Checkout Screen - Payment Method UI (1 hour)

**Objective**: Replace payment method chips with Cash + Stripe, and integrate Stripe Checkout.

**File**: `lib/frontend/features/checkout/checkout_screen.dart` (modify)

**Changes**:

1. **Update availablePaymentMethods getter** (line ~1120):

```dart
List<PaymentMethod> get availablePaymentMethods {
  // Only Cash + Stripe for all order types
  return [PaymentMethod.cash, PaymentMethod.stripe];
}
```

2. **Update payment method selection logic** (line ~1150):

Replace PayMongo-specific logic with Stripe logic:

```dart
// OLD: if (paymentMethod.isPayMongo) { handle PayMongo }
// NEW:
if (paymentMethod == PaymentMethod.stripe) {
  // Will be handled by Stripe Checkout modal
  return;
}
```

3. **Add Stripe Checkout button** (after payment method chips):

```dart
if (_selectedPayment == PaymentMethod.stripe) {
  const SizedBox(height: 12),
  BrandButton(
    label: 'Pay with Stripe',
    isLoading: _isProcessingStripePayment,
    onPressed: _handleStripeCheckout,
  ),
  const SizedBox(height: 8),
  Text(
    'You will be redirected to Stripe Checkout to complete payment securely.',
    style: GoogleFonts.figtree(
      fontSize: 11.5,
      color: muteCol,
      fontStyle: FontStyle.italic,
    ),
  ),
}
```

4. **Implement `_handleStripeCheckout()` method**:

```dart
Future<void> _handleStripeCheckout() async {
  try {
    setState(() => _isProcessingStripePayment = true);

    // 1. Call Cloud Function to create order + payment intent
    final ordersNotifier = ref.read(ordersProvider.notifier);
    final result = await ordersNotifier.createStripeCheckout(
      cartItems: cart.lines,
      orderType: _selectedType,
      paymentMethod: PaymentMethod.stripe,
      deliveryCoords: _deliveryCoords,
      pickupTime: _selectedPickupTime,
      orderNote: _orderNote,
    );

    if (!result['success']) {
      throw Exception(result['error'] ?? 'Failed to create order');
    }

    final clientSecret = result['clientSecret'];
    final orderId = result['order']['id'];

    // 2. Open Stripe Checkout in web view or modal
    if (kIsWeb) {
      // Web: use Stripe.js or redirect to Stripe Checkout
      await _openStripeCheckoutWeb(clientSecret, orderId);
    } else {
      // Mobile: use stripe_payment_intent_flutter or similar
      await _openStripeCheckoutMobile(clientSecret, orderId);
    }

    setState(() => _isProcessingStripePayment = false);
    
  } catch (e) {
    setState(() => _isProcessingStripePayment = false);
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text('Payment error: $e')),
    );
  }
}

Future<void> _openStripeCheckoutWeb(
  String clientSecret,
  String orderId,
) async {
  // Load Stripe.js script and open Checkout modal
  // This requires js package for web interop
  // Implementation depends on flutter_stripe or similar
}

Future<void> _openStripeCheckoutMobile(
  String clientSecret,
  String orderId,
) async {
  // Open payment confirmation modal
  // Implementation depends on stripe_payment_intent_flutter or native bridge
}
```

**Testing**:
- ✅ Checkout renders "Cash" and "Stripe Card" buttons only
- ✅ GCash/Maya/Counter are hidden
- ✅ Clicking "Pay with Stripe" button triggers checkout flow
- ✅ Payment method chips update correctly

---

#### Task 2.4: Integrate Stripe Checkout (Web) (1 hour)

**Objective**: Add Stripe.js integration for web platform.

**File**: `web/index.html` (add Stripe script)

```html
<!DOCTYPE html>
<html>
<head>
  <!-- ... existing head content ... -->
  
  <!-- Stripe.js for checkout -->
  <script src="https://js.stripe.com/v3/"></script>
  
  <script src="main.dart.js" type="application/javascript"></script>
</head>
<body>
  <!-- ... -->
</body>
</html>
```

**File**: `lib/frontend/services/stripe_checkout_service.dart` (create new)

```dart
import 'dart:js' as js;
import 'package:flutter_dotenv/flutter_dotenv.dart';

class StripeCheckoutService {
  static final StripeCheckoutService _instance = 
      StripeCheckoutService._internal();

  factory StripeCheckoutService() => _instance;
  StripeCheckoutService._internal();

  late js.JsObject? _stripe;

  Future<void> initialize() async {
    final publicKey = dotenv.env['STRIPE_PUBLIC_KEY'];
    if (publicKey == null || publicKey.isEmpty) {
      throw Exception('STRIPE_PUBLIC_KEY not configured');
    }

    // Initialize Stripe.js (web only)
    try {
      _stripe = js.context['Stripe'](publicKey) as js.JsObject?;
    } catch (e) {
      print('Stripe.js initialization error: $e');
      _stripe = null;
    }
  }

  Future<bool> redirectToCheckout({
    required String clientSecret,
    required String orderId,
  }) async {
    if (_stripe == null) {
      throw Exception('Stripe.js not initialized');
    }

    try {
      // Call Stripe.js confirmCardPayment or use Checkout modal
      final result = await _stripe!.callMethod(
        'confirmCardPayment',
        [clientSecret],
      );

      if (result['error'] != null) {
        throw Exception(result['error']['message']);
      }

      // Payment succeeded
      return true;

    } catch (e) {
      print('Stripe checkout error: $e');
      rethrow;
    }
  }
}
```

**Testing**:
- ✅ Stripe.js loads in web app
- ✅ Payment modal opens when "Pay with Stripe" clicked
- ✅ Card fields accept input
- ✅ Payment succeeds/fails correctly

---

#### Task 2.5: Update Orders Provider - Stripe Support (1 hour)

**Objective**: Add Stripe checkout method to orders provider.

**File**: `lib/frontend/features/orders/orders_provider.dart` (modify)

**Add new methods**:

```dart
class OrdersNotifier extends StateNotifier<OrdersState> {
  
  // ... existing methods ...

  /// Create Stripe checkout order (server-side payment intent)
  Future<Map<String, dynamic>> createStripeCheckout({
    required List<CartLine> cartItems,
    required OrderType orderType,
    required PaymentMethod paymentMethod,
    required LatLng deliveryCoords,
    required String pickupTime,
    required String orderNote,
  }) async {
    try {
      final userProfile = await _auth.currentUser?.get();
      if (userProfile == null) {
        throw Exception('User not authenticated');
      }

      // Call Cloud Function /placeOrder
      final callable = FirebaseFunctions.instance.httpsCallable('placeOrder');
      final result = await callable.call({
        'cartItems': cartItems.map((line) => {
          'id': line.id,
          'name': line.name,
          'quantity': line.qty,
          'price': line.price,
        }).toList(),
        'orderType': orderType.value,
        'pickupSubChoice': ..., // TODO: get from checkout state
        'paymentMethod': paymentMethod.value,
        'deliveryCoords': {
          'lat': deliveryCoords.latitude,
          'lng': deliveryCoords.longitude,
        },
        'pickupTime': pickupTime,
        'orderNote': orderNote,
        'customerId': userProfile.id,
        'customerEmail': userProfile.email,
        'customerPhone': userProfile.phone,
      });

      return {
        'success': result.data['success'] ?? false,
        'order': result.data['order'],
        'clientSecret': result.data['clientSecret'],
        'paymentIntentId': result.data['paymentIntentId'],
        'error': result.data['error'],
      };

    } catch (e) {
      print('createStripeCheckout error: $e');
      return {
        'success': false,
        'error': e.toString(),
      };
    }
  }

  /// Verify Stripe payment completion
  Future<bool> verifyStripePayment(String paymentIntentId) async {
    try {
      final callable = 
          FirebaseFunctions.instance.httpsCallable('verifyStripePayment');
      final result = await callable.call({'paymentIntentId': paymentIntentId});

      return result.data['success'] ?? false;

    } catch (e) {
      print('verifyStripePayment error: $e');
      return false;
    }
  }
}
```

**Testing**:
- ✅ `createStripeCheckout()` calls Cloud Function successfully
- ✅ Payment intent ID returned from backend
- ✅ `verifyStripePayment()` checks payment status
- ✅ Error handling works

---

### PHASE 3: ORDER MODEL & REPOSITORY (1.5 hours)

#### Task 3.1: Update Order Repository (1 hour)

**Objective**: Modify `placeOrder()` method to work with new Stripe implementation and migrate payment status tracking.

**File**: `lib/backend/repositories/order_repository.dart` (modify)

**Key Changes**:

1. **Remove PayMongo-specific code**:
   - Remove `createPayMongoCheckout()` method
   - Remove PayMongo webhook verification logic
   - Remove PayMongoService initialization

2. **Add Stripe payment verification**:

```dart
class OrderRepository {

  /// Get payment status for an order (Stripe version)
  Future<PaymentStatus> getPaymentStatus(String orderId) async {
    try {
      final doc = await _firestore.collection('orders').doc(orderId).get();
      if (!doc.exists) return PaymentStatus.unpaid;

      final data = doc.data() as Map<String, dynamic>;
      final statusStr = data['paymentStatus'] as String?;

      return PaymentStatus.values.firstWhere(
        (e) => e.value == statusStr,
        orElse: () => PaymentStatus.unpaid,
      );
    } catch (e) {
      print('getPaymentStatus error: $e');
      return PaymentStatus.unpaid;
    }
  }

  /// Mark order as paid (for cash payments)
  Future<void> markOrderAsPaid(String orderId, String staffUid) async {
    try {
      await _firestore.collection('orders').doc(orderId).update({
        'paymentStatus': PaymentStatus.paid.value,
        'paymentHandledBy': staffUid,
        'paymentHandledAt': FieldValue.serverTimestamp(),
        'paidAt': FieldValue.serverTimestamp(),
        'updatedAt': FieldValue.serverTimestamp(),
      });
    } catch (e) {
      print('markOrderAsPaid error: $e');
      rethrow;
    }
  }
}
```

**Testing**:
- ✅ `placeOrder()` method still works for cash payments
- ✅ PayMongo references removed
- ✅ Stripe fields properly stored
- ✅ Payment verification methods work

---

#### Task 3.2: Update Cart/Checkout Integration (30 minutes)

**Objective**: Ensure cart clearing and order confirmation flow work with Stripe.

**Changes**:

1. **Update checkout success handler**:
   - After Stripe payment succeeds: clear cart
   - Navigate to order confirmation screen
   - Show order receipt

2. **Update order confirmation screen**:
   - Show Stripe payment method badge
   - Remove PayMongo confirmation message
   - Add Stripe receipt details

**Testing**:
- ✅ Cart clears after successful payment
- ✅ Order confirmation screen displays correctly
- ✅ No PayMongo references remain

---

### PHASE 4: TESTING & INTEGRATION (3 hours)

#### Task 4.1: Stripe Webhook Testing (1 hour)

**Objective**: Test webhook delivery locally and verify order updates.

**Setup**:

1. **Install Stripe CLI**: https://stripe.com/docs/stripe-cli
2. **Login to Stripe account**:
   ```bash
   stripe login
   ```
3. **Forward webhooks locally**:
   ```bash
   stripe listen --forward-to localhost:5000/stripe-webhook
   ```
4. **Get webhook secret from CLI output**, paste into `.env`:
   ```env
   STRIPE_ENDPOINT_SECRET=whsec_...
   ```

**Manual Test**:

```bash
# Trigger test payment succeeded event
stripe trigger payment_intent.succeeded

# Verify order status changed to 'paid' in Firestore
```

**Testing Checklist**:
- ✅ Stripe CLI connects successfully
- ✅ Webhook forwarding works
- ✅ Firestore order updates on webhook event
- ✅ Payment status transitions correctly
- ✅ No duplicate updates on webhook retry

---

#### Task 4.2: End-to-End Payment Flow (1 hour)

**Objective**: Test complete payment flow from checkout to confirmation.

**Test Scenario 1: Cash Payment**
1. Add items to cart
2. Go to checkout
3. Select "Cash" payment
4. Submit order
5. ✅ Order created with status 'unpaid'
6. ✅ No payment intent created
7. ✅ Staff can manually mark as paid

**Test Scenario 2: Stripe Payment (Success)**
1. Add items to cart
2. Go to checkout
3. Select "Stripe Card" payment
4. Click "Pay with Stripe"
5. ✅ Cloud Function /placeOrder called
6. ✅ Payment intent created
7. ✅ Stripe Checkout modal opens
8. Use test card: 4242 4242 4242 4242 (success)
9. ✅ Payment succeeds
10. ✅ Webhook fires: payment_intent.succeeded
11. ✅ Order status updates to 'paid'
12. ✅ Confirmation screen shows payment received

**Test Scenario 3: Stripe Payment (Decline)**
1. Repeat scenario 2 but use card: 4000 0000 0000 0002 (decline)
2. ✅ Payment fails
3. ✅ Webhook fires: payment_intent.payment_failed
4. ✅ Order status updates to 'failed'
5. ✅ Error message shown to user
6. ✅ User can retry checkout

**Test Scenario 4: Network Failure**
1. Go through checkout with Stripe
2. Close browser/app before payment completes
3. ✅ Order still exists in Firestore (created before payment)
4. ✅ Webhook eventually confirms/fails payment
5. ✅ Order status updates asynchronously

**Stripe Test Cards**:
- ✅ **Success**: 4242 4242 4242 4242
- ✅ **Decline**: 4000 0000 0000 0002
- ✅ **Require Auth**: 4000 0025 0000 3155
- Use any future expiry + any CVC

**Testing Checklist**:
- ✅ All 4 scenarios pass
- ✅ No PayMongo references in flow
- ✅ Cart clears after payment
- ✅ Order confirmation displays correctly
- ✅ Staff can still mark cash as paid

---

#### Task 4.3: Edge Cases & Error Handling (1 hour)

**Objective**: Handle payment failures, timeouts, and edge cases gracefully.

**Edge Cases**:

1. **Payment Intent Expires** (15 minutes TTL)
   - If customer doesn't complete payment within 15 min
   - ✅ Show "Session expired, please try again"
   - ✅ Allow user to initiate new checkout

2. **Duplicate Payment Intent**
   - Idempotency key: use orderId + timestamp
   - ✅ Prevent double charging

3. **Webhook Timeout**
   - Stripe retries webhook for 3 days
   - ✅ Webhook handler is idempotent
   - ✅ Payment status updates only once per intent

4. **Customer Closes Payment Modal**
   - ✅ Order remains in Firestore
   - ✅ Payment status stays 'pending'
   - ✅ Checkout can be retried

5. **Refund Scenario**
   - Admin initiates refund from Stripe Dashboard
   - ✅ Webhook fires: charge.refunded
   - ✅ Order status updates to 'refunded'
   - ✅ Firestore tracks refund metadata

**Error Messages** (user-friendly):
- "Payment declined. Please check your card details."
- "Payment processing failed. Please try again."
- "Your payment session has expired. Please start over."
- "Unexpected error. Please contact support."

**Testing Checklist**:
- ✅ Payment failure handled gracefully
- ✅ Timeouts don't crash app
- ✅ Duplicate payments prevented
- ✅ Refunds tracked correctly
- ✅ All error messages displayed

---

#### Task 4.4: Mobile Payments (Apple Pay, Google Pay) [OPTIONAL]

**Objective**: Support mobile payment methods in Stripe.

**Note**: This is optional for MVP; Stripe Checkout handles mobile automatically.

**For Future Implementation**:
- Use `flutter_stripe` package
- Implement native platform channel for iOS/Android
- Call Stripe Payment Intent API from native code
- Handle payment confirmation callbacks

**Current MVP Approach**:
- Use Stripe Checkout hosted page (web modal)
- Stripe.js automatically detects device type
- Apple Pay/Google Pay work automatically

**Testing Checklist** (Future):
- ✅ Apple Pay button appears on iOS
- ✅ Google Pay button appears on Android
- ✅ Payment flows complete successfully

---

## Database Schema Changes

### Order Collection Updates

**Before (PayMongo)**:
```firestore
orders/{id}
├─ payment: "gcash" | "maya" | "card" | "cash"
├─ paymentStatus: "unpaid" | "pending" | "paid"
├─ paymongoCheckoutId: "string"
├─ paymongoCheckoutUrl: "string"
├─ paymongoPaymentId: "string"
├─ paymentHandledBy: null (staff only)
└─ paymentHandledAt: null (staff only)
```

**After (Stripe + Cash)**:
```firestore
orders/{id}
├─ payment: "cash" | "stripe"
├─ paymentStatus: "unpaid" | "pending" | "paid" | "failed" | "cancelled" | "refunded"
├─ stripePaymentIntentId: "pi_1234..."  (new)
├─ stripePaymentId: "ch_1234..."        (new, populated by webhook)
├─ stripePaymentMethodId: "pm_1234..."  (new, optional)
├─ stripePaymentFailureReason: null     (new, populated on failure)
├─ paymentHandledBy: null               (staff only, for cash)
├─ paymentHandledAt: null               (staff only, for cash)
├─ paidAt: timestamp                    (new, Stripe webhook timestamp)
└─ [all existing order fields unchanged]
```

### Migration Strategy

**Backward Compatibility**:
- Old orders with `paymongoCheckoutId` still display correctly
- Order history not affected
- New orders use Stripe fields only

**No data migration needed** (optional cleanup in future):
```firestore
// Future cleanup script (not required for MVP)
db.collection('orders')
  .where('paymongoCheckoutId', '!=', null)
  .get()
  .then(batch => batch.docs.forEach(doc => 
    doc.ref.update({
      paymongoCheckoutId: FieldValue.delete(),
      paymongoCheckoutUrl: FieldValue.delete(),
      paymongoPaymentId: FieldValue.delete(),
    })
  ))
```

---

## Environment Configuration

### Development (.env)

```env
# Stripe Test Mode Keys
STRIPE_PUBLIC_KEY=pk_test_51UhEx5BSWIXCkxCth36JBfsRsJJRfhWSPGqa1zph67YKV9TWFNM5mRhXMbjuZDWzRxIvvLTGoH2rxs0GUIe79oac00UW1zDgby
STRIPE_SECRET_KEY=sk_test_[ROTATED_KEY]
STRIPE_ENDPOINT_SECRET=whsec_test_[WEBHOOK_SECRET]

# Keep existing configs
SMTP_HOST=smtp.gmail.com
SMTP_PORT=465
# ... rest of configs
```

### Production (.env.production)

```env
# Stripe Live Mode Keys (apply after testing complete)
STRIPE_PUBLIC_KEY=pk_live_...
STRIPE_SECRET_KEY=sk_live_...
STRIPE_ENDPOINT_SECRET=whsec_live_...
```

### Firebase Cloud Functions Environment

**Method 1: Console UI**
1. Go to Firebase Console > Cloud Functions > stripeWebhook
2. Click "RUNTIME SETTINGS"
3. Add environment variables:
   - `STRIPE_SECRET_KEY=sk_test_...`
   - `STRIPE_ENDPOINT_SECRET=whsec_test_...`
4. Save and redeploy

**Method 2: CLI**
```bash
firebase functions:config:set stripe.secret="sk_test_..." stripe.webhook="whsec_test_..."
firebase deploy --only functions
```

---

## Testing Strategy

### Local Testing

#### 1. Backend (Firebase Emulator)
```bash
# Start Firebase emulator
firebase emulators:start

# Functions run locally on port 5001
# Firestore runs locally on port 8080
```

#### 2. Stripe Webhook Testing
```bash
# Install Stripe CLI
# https://stripe.com/docs/stripe-cli

# Login and forward webhooks
stripe login
stripe listen --forward-to http://localhost:5001/stripeWebhook

# In another terminal, trigger test events
stripe trigger payment_intent.succeeded
```

#### 3. Frontend (Flutter)
```bash
# Web development
flutter run -d chrome

# Mobile (simulator/emulator)
flutter run -d ios  # or android
```

### Integration Testing Checklist

- [ ] **Stripe SDK initializes** in Cloud Functions
- [ ] **Payment intent created** with correct amount/metadata
- [ ] **Webhook verifies** signature correctly
- [ ] **Order status updates** on webhook success
- [ ] **Cart clears** after payment
- [ ] **Error handling** for failed/declined payments
- [ ] **Mobile responsiveness** of Stripe Checkout modal
- [ ] **Offline scenario**: order created, payment confirmed later
- [ ] **Idempotency**: same webhook event processed only once
- [ ] **Refund flow**: order status updates on refund

---

## Deployment Checklist

### Phase 1: Pre-Deployment
- [ ] All Stripe test keys rotated and secured
- [ ] Cloud Functions code reviewed and tested locally
- [ ] Firestore rules updated and tested
- [ ] `.env` file has test keys (not production)
- [ ] GitHub Actions CI/CD passing
- [ ] Firebase CLI authenticated

### Phase 2: Deploy Backend
```bash
# 1. Deploy Cloud Functions
firebase deploy --only functions

# Verify functions deployed:
firebase functions:list

# 2. Deploy Firestore rules
firebase deploy --only firestore:rules

# 3. Set environment variables in Cloud Console
# (see Environment Configuration section above)
```

### Phase 3: Deploy Frontend
```bash
# 1. Build Flutter web
flutter build web --release --base-href="/orderacoffee/"

# 2. Deploy to GitHub Pages (CI/CD auto)
git add .
git commit -m "Stripe integration: Payment flow with server-side intents"
git push -u origin main

# GitHub Actions automatically:
# - Runs flutter pub get
# - Builds flutter web
# - Deploys to GitHub Pages
```

### Phase 4: Stripe Configuration
- [ ] Add webhook endpoint in Stripe Dashboard
  - URL: `https://[PROJECT].cloudfunctions.net/stripeWebhook`
  - Events: `payment_intent.succeeded`, `payment_intent.payment_failed`, `payment_intent.canceled`
  - Copy signing secret to Cloud Functions env vars

### Phase 5: Testing in Staging
- [ ] Test cash payment flow end-to-end
- [ ] Test Stripe payment with test card 4242...
- [ ] Test payment decline with 4000 0000 0000 0002
- [ ] Verify webhook updates order status
- [ ] Verify order confirmation email sent
- [ ] Check Firebase logs for errors

### Phase 6: Go Live (Production Keys)
- [ ] Switch to Stripe live mode keys
- [ ] Update Cloud Functions environment variables
- [ ] Update Firebase Hosting .env
- [ ] Add production webhook endpoint in Stripe Dashboard
- [ ] Test with real credit card (small amount)
- [ ] Monitor Firebase logs for errors

### Verification Steps

```bash
# 1. Verify Cloud Functions deployed
firebase functions:list
# Output should show: stripeWebhook, placeOrder

# 2. Verify function logs
firebase functions:log --lines 100

# 3. Verify Firestore rules active
firebase rules:get

# 4. Test order creation
# (via Flutter app UI)
# Check Firestore: should have stripePaymentIntentId

# 5. Trigger test webhook
stripe trigger payment_intent.succeeded
# Check Firestore: order paymentStatus should update to 'paid'

# 6. Verify deployment to GitHub Pages
curl https://mykhelcs.github.io/orderacoffee/
# Should load app without errors
```

---

## Rollback Plan

If issues arise post-deployment:

### Option 1: Quick Rollback (Disable Stripe, Keep Cash)
1. Revert checkout_screen.dart to show only "Cash" payment
2. Comment out Stripe Cloud Function calls
3. Push to GitHub
4. CI/CD auto-deploys

### Option 2: Full Rollback
```bash
# Revert last commit
git revert HEAD

# Redeploy previous Cloud Functions version
firebase deploy --only functions

# Verify app works
```

---

## Task Summary & Effort Estimation

| Phase | Task | Effort | Status |
|-------|------|--------|--------|
| 1 | Stripe SDK + Payment Intent | 1 hr | ⏳ Ready |
| 1 | /placeOrder Cloud Function | 1.5 hrs | ⏳ Ready |
| 1 | /stripe-webhook Cloud Function | 1.5 hrs | ⏳ Ready |
| 1 | Firestore Schema + Rules | 45 min | ⏳ Ready |
| 1 | Environment Variables | 30 min | ⏳ Ready |
| **Phase 1 Total** | **Backend** | **5-6 hrs** | |
| 2 | Order Model + PaymentMethod Enum | 1 hr | ⏳ Ready |
| 2 | Checkout Payment UI | 1.5 hrs | ⏳ Ready |
| 2 | Stripe.js Integration (Web) | 1 hr | ⏳ Ready |
| 2 | Orders Provider - Stripe | 1 hr | ⏳ Ready |
| **Phase 2 Total** | **Frontend** | **4.5 hrs** | |
| 3 | Order Repository Updates | 1 hr | ⏳ Ready |
| 3 | Cart/Checkout Integration | 30 min | ⏳ Ready |
| **Phase 3 Total** | **Models/Repos** | **1.5 hrs** | |
| 4 | Webhook Testing | 1 hr | ⏳ Ready |
| 4 | End-to-End Flow Testing | 1 hr | ⏳ Ready |
| 4 | Edge Cases + Error Handling | 1 hr | ⏳ Ready |
| 4 | Mobile Payments [OPTIONAL] | - | ⏳ Future |
| **Phase 4 Total** | **Testing** | **3 hrs** | |
| **TOTAL** | **Stripe Integration** | **~14-15 hrs** | ⏳ Ready |

---

## Success Criteria

✅ **MVP Complete When**:
1. Checkout offers "Cash" or "Stripe Card" (no GCash/Maya/Counter)
2. Cash payments: order created, staff confirms via dashboard
3. Stripe payments: payment intent created, Checkout modal opens
4. Webhook: order status updates to 'paid' automatically
5. Order confirmation: displays payment method + receipt
6. No PayMongo references remain in code
7. All tests pass (local + CI/CD)
8. Deployed to GitHub Pages without errors

---

## Post-Implementation

### Future Enhancements

- [ ] Apple Pay + Google Pay support (native)
- [ ] Subscription discounts for repeat customers
- [ ] Payment retry on failure
- [ ] Invoices via Stripe Dashboard
- [ ] Multi-currency support (future markets)
- [ ] Split payments (staff tips, loyalty points)
- [ ] Payment analytics dashboard

---

**Last Updated**: November 10, 2026  
**Status**: Planning Complete ✅ Ready for Implementation  
**Next Step**: User confirms plan → Proceed to execution
