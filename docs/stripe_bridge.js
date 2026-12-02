// Stripe.js Payment Element bridge for Flutter Web.
// Expects https://js.stripe.com/v3/ to be loaded first in web/index.html.
(function () {
  const sessions = new Map();

  window.cafeGoStripeMount = function (container, publicKey, clientSecret) {
    try {
      if (!window.Stripe) {
        return 'Stripe.js failed to load. Check your connection and reload.';
      }
      if (!publicKey || !clientSecret) {
        return 'Missing Stripe publishable key or PaymentIntent client secret.';
      }

      const stripe = window.Stripe(publicKey);
      const elements = stripe.elements({
        clientSecret: clientSecret,
        appearance: {
          theme: 'stripe',
          variables: {
            borderRadius: '10px',
          },
        },
      });

      container.style.width = '100%';
      container.style.minHeight = '240px';
      container.innerHTML = '';
      const mountNode = document.createElement('div');
      mountNode.style.width = '100%';
      container.appendChild(mountNode);

      const paymentElement = elements.create('payment');
      paymentElement.mount(mountNode);

      sessions.set(clientSecret, {
        stripe: stripe,
        elements: elements,
        paymentElement: paymentElement,
      });
      return '';
    } catch (err) {
      return (err && err.message) ? err.message : String(err);
    }
  };

  window.cafeGoStripeConfirm = async function (clientSecret) {
    const session = sessions.get(clientSecret);
    if (!session) {
      return JSON.stringify({
        succeeded: false,
        cancelled: false,
        errorMessage: 'Stripe payment form is not initialized. Please try again.',
      });
    }

    try {
      const result = await session.stripe.confirmPayment({
        elements: session.elements,
        redirect: 'if_required',
      });

      if (result.error) {
        return JSON.stringify({
          succeeded: false,
          cancelled: false,
          errorMessage: result.error.message || 'Payment confirmation failed.',
        });
      }

      const pi = result.paymentIntent || {};
      const status = (pi.status || '').toLowerCase();
      const succeeded = status === 'succeeded' || status === 'processing';
      return JSON.stringify({
        succeeded: succeeded,
        cancelled: false,
        paymentIntentId: pi.id || null,
        paymentMethodId: typeof pi.payment_method === 'string' ? pi.payment_method : null,
        status: status,
        errorMessage: succeeded ? null : ('Payment status: ' + (pi.status || 'incomplete')),
      });
    } catch (err) {
      return JSON.stringify({
        succeeded: false,
        cancelled: false,
        errorMessage: (err && err.message) ? err.message : String(err),
      });
    }
  };

  window.cafeGoStripeUnmount = function (clientSecret) {
    const session = sessions.get(clientSecret);
    if (session && session.paymentElement && session.paymentElement.destroy) {
      try {
        session.paymentElement.destroy();
      } catch (_) {}
    }
    sessions.delete(clientSecret);
  };
})();
