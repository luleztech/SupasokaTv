import 'package:flutter_test/flutter_test.dart';
import 'package:supasoka/config/payment_helpers.dart';

void main() {
  group('payment status is never read from the API call result', () {
    test('a bare top-level status "success" is not a payment state', () {
      expect(paymentStatusFromCheckResponse({'status': 'success'}), isNull);
      expect(isPaymentCompleted(paymentStatusFromCheckResponse({'status': 'success'})), isFalse);
      expect(isPaymentCompleted(paymentStatusFromCheckResponse({'status': 'OK'})), isFalse);
    });

    test('generic truthy words are not "paid"', () {
      for (final w in ['OK', 'TRUE', '1', 'true', 'ok']) {
        expect(isPaymentCompleted(w), isFalse, reason: w);
      }
    });

    test('a pending order stays pending even when the call said success', () {
      final st = paymentStatusFromCheckResponse({
        'status': 'success',
        'paymentStatus': 'PENDING',
      });
      expect(isPaymentCompleted(st), isFalse);
    });

    test('a real completed payment is recognised', () {
      final st = paymentStatusFromCheckResponse({
        'status': 'success',
        'paymentStatus': 'COMPLETED',
      });
      expect(isPaymentCompleted(st), isTrue);
    });

    test('failed and cancelled orders are terminal failures', () {
      expect(isPaymentTerminalFailure('FAILED'), isTrue);
      expect(isPaymentTerminalFailure('CANCELLED'), isTrue);
      expect(isPaymentCompleted('FAILED'), isFalse);
    });
  });
}
