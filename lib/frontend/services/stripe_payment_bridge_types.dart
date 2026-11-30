/// Shared result returned by platform-specific Stripe confirmation bridges.
class StripeConfirmationResult {
  const StripeConfirmationResult({
    required this.succeeded,
    this.cancelled = false,
    this.paymentIntentId,
    this.paymentMethodId,
    this.status,
    this.errorMessage,
  });

  final bool succeeded;
  final bool cancelled;
  final String? paymentIntentId;
  final String? paymentMethodId;
  final String? status;
  final String? errorMessage;
}
