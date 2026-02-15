# Cross-App IAP Playbook (Portable Template)

This document is designed to be copied into any iOS app repo and used to implement the same purchase flow pattern.

Important:

- Reuse the architecture and code pattern.
- Do **not** reuse Teslatlas subscription/product identifiers in other apps.

## 0) Fill These Values First (Per App)

Replace these placeholders before implementation:

- `APP_NAME`: e.g. `MyNewApp`
- `BUNDLE_ID`: e.g. `com.company.mynewapp`
- `SUBSCRIPTION_PRODUCT_ID`: e.g. `com.company.mynewapp.yearly`
- `SUBSCRIPTION_GROUP_DISPLAY_NAME`: e.g. `MyNewApp Access`
- `SUBSCRIPTION_GROUP_ID`: from App Store Connect for this app
- `SUBSCRIPTION_APPLE_INTERNAL_ID`: yearly product Apple/internal ID for this app
- `SUBSCRIPTION_PERIOD_ISO8601`: usually `P1Y`
- `TRIAL_PERIOD_ISO8601`: usually `P1W` for 7-day trial
- `APP_STORE_SERVER_KEY_ID` (optional, server-side only)
- `APP_STORE_SERVER_ISSUER_ID` (optional, server-side only)

## 1) What Can Be Reused vs Must Be New

Can be reused across apps:

- `SubscriptionManager` architecture (StoreKit 2 product loading, purchase, restore, entitlement checks)
- Paywall UI pattern
- Onboarding + root gating pattern
- Build-flag dev bypass pattern (`#if DEV_UNLOCK`)
- QA matrix and testing process

Must be new per app:

- Product ID
- Subscription group ID
- Subscription group in App Store Connect (recommended)
- Product internal/Apple ID
- App Store Connect product records and pricing setup for that app

Notes:

- The app should never hardcode currency amount (like `£9.99`).
- Use StoreKit localized pricing (`product.displayPrice`) for each storefront.

## 2) Target Business Model

- Auto-renewable yearly subscription
- 7-day free trial (configured as 1-week introductory offer)
- After trial, recurring yearly billing at localized App Store price
- Mandatory paywall access control (unless explicit dev/demo bypass)

## 3) App Store Connect Setup (Per App)

1. Create auto-renewable subscription group for the app.
2. Create yearly subscription product with `SUBSCRIPTION_PRODUCT_ID`.
3. Set recurring period to `SUBSCRIPTION_PERIOD_ISO8601` (`P1Y`).
4. Add introductory free trial with `TRIAL_PERIOD_ISO8601` (`P1W`).
5. Configure price tiers in App Store Connect.

Result:

- StoreKit returns localized price for each country.
- App renders that price dynamically (no hardcoded region pricing).

## 4) Local StoreKit Test File (Xcode)

Create or update:

- `YourApp/YourApp.storekit`

Required fields in `.storekit`:

- `productID`: `SUBSCRIPTION_PRODUCT_ID`
- `subscriptionGroupID`: `SUBSCRIPTION_GROUP_ID`
- group `name`: `SUBSCRIPTION_GROUP_DISPLAY_NAME`
- product internal ID: `SUBSCRIPTION_APPLE_INTERNAL_ID`
- `introductoryOffer` payment mode free + period `TRIAL_PERIOD_ISO8601`
- recurring period `SUBSCRIPTION_PERIOD_ISO8601`

Attach `.storekit` to schemes (both Test and Launch actions):

- `YourApp.xcodeproj/xcshareddata/xcschemes/YourApp.xcscheme`
- Any dev scheme(s), e.g. `YourApp (Dev).xcscheme`

## 5) Swift Implementation Pattern

### 5.1 Subscription Manager (StoreKit 2)

Create:

- `YourApp/Core/Services/SubscriptionManager.swift`

Behavior:

- Load product by `SUBSCRIPTION_PRODUCT_ID`.
- Purchase via `product.purchase()`.
- Restore via `AppStore.sync()`.
- Verify transactions (`VerificationResult`).
- Refresh entitlement via `Transaction.currentEntitlements`.
- Expose:
  - `product`
  - `isLoading`
  - `loadError`
  - `status` (`active`, `trial`, `inactive`)
  - `isSubscribed`

### 5.2 Paywall UI

Create:

- `YourApp/Views/PaywallView.swift`

Must be dynamic (StoreKit-driven):

- Price: `product.displayPrice`
- Recurring period text from `product.subscription?.subscriptionPeriod`
- Trial duration from `product.subscription?.introductoryOffer?.period`
- Trial state from `product.subscription?.introductoryOffer?.paymentMode == .freeTrial`

Do not hardcode:

- currency symbols
- numeric prices
- trial duration labels

### 5.3 Onboarding + Root Gate

Onboarding:

- Include paywall step when `!subscriptionManager.isSubscribed`.

Root router:

- If onboarding done and user not subscribed, show paywall instead of main app.

This ensures no accidental bypass.

### 5.4 Dev Bypass Safety

Use compile flag only:

```swift
#if DEV_UNLOCK
return true
#else
return false
#endif
```

Never ship always-true paywall bypass logic.

## 6) AI/Codex Execution Prompt (Copy/Paste)

Use this prompt inside a new app repo after filling placeholders:

```text
Implement StoreKit 2 subscription in this iOS app using docs/in-app-purchase-playbook.md.
Use this app-specific config:
- Product ID: <SUBSCRIPTION_PRODUCT_ID>
- Subscription group display name: <SUBSCRIPTION_GROUP_DISPLAY_NAME>
- Subscription group ID: <SUBSCRIPTION_GROUP_ID>
- Product internal ID: <SUBSCRIPTION_APPLE_INTERNAL_ID>
- Trial: <TRIAL_PERIOD_ISO8601>
- Recurring period: <SUBSCRIPTION_PERIOD_ISO8601>

Requirements:
1) Create/attach StoreKit config to launch/test schemes.
2) Implement SubscriptionManager with purchase/restore/entitlement checks.
3) Build paywall with StoreKit-driven trial and localized pricing (no hardcoded amounts).
4) Gate onboarding + root app behind subscription.
5) Keep DEV_UNLOCK compile-flag bypass for dev only.
6) Run build and report changed files.
```

## 7) Porting Checklist

1. Fill placeholders in Section 0.
2. Create app-specific App Store Connect subscription product.
3. Create/update app-specific `.storekit` config.
4. Attach `.storekit` to scheme Launch/Test actions.
5. Implement manager + paywall + gating pattern.
6. Build and validate in simulator with StoreKit config.
7. Validate in TestFlight with Sandbox account.

## 8) QA Matrix

1. Fresh install, no purchase:
   - Onboarding reaches paywall.
   - Main app blocked.
2. Product load success:
   - Localized recurring price visible.
   - Trial label matches intro offer duration.
3. Purchase success:
   - Entitlement active.
   - User passes paywall.
4. Trial active:
   - User treated as subscribed.
5. Restore:
   - Existing entitlement unlocks app.
6. Purchase cancelled:
   - No crash, stays on paywall.
7. Missing `.storekit` in simulator test:
   - Product load fails (expected negative test).

## 9) Teslatlas Values (Reference Only, Do Not Reuse in Other Apps)

- Product ID: `com.magrathean.teslatlas.yearly`
- Subscription group display name: `Teslastlas Access`
- Subscription group ID: `21883799`
- Product internal ID: `6757523537`
- Trial: `P1W`
- Recurring period: `P1Y`

Integration refs (server-side only):

- Key ID: `UX8LWMUH6D`
- Issuer ID: `c94a9c41-8dea-41f4-be10-cbf249af11bd`

Again:

- These IDs are for Teslatlas setup reference.
- For another app, create and use that app’s own IDs.
