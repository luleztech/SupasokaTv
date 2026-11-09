import 'package:flutter_test/flutter_test.dart';
import 'package:supaadmin/models/payment_txn.dart';
import 'package:supaadmin/screens/payments_screen.dart';

void main() {
  Map<String, dynamic> row({
    String status = 'PENDING',
    bool unlocked = false,
    String? name = 'Asha',
    String? phone = '0712345678',
  }) =>
      {
        'orderId': 'SP-123',
        'publicId': 'User-ab12c',
        'userName': name,
        'phone': phone,
        'userNumber': '0700000000',
        'planId': 'p1',
        'planLabel': 'Mwezi 1',
        'amountTzs': '5000',
        'status': status,
        'unlocked': unlocked,
        'createdAtMs': 1700000000000,
        'updatedAtMs': 1700000001000,
      };

  test('parses a transaction and numeric strings', () {
    final t = PaymentTxn.fromJson(row());
    expect(t.orderId, 'SP-123');
    expect(t.amountTzs, 5000);
    expect(t.displayName, 'Asha');
    expect(t.displayPhone, '0712345678');
  });

  test('falls back to registered number and placeholder name', () {
    final t = PaymentTxn.fromJson(row(name: null, phone: null));
    expect(t.displayName, 'Bila jina');
    expect(t.displayPhone, '0700000000');
  });

  test('state buckets', () {
    expect(PaymentTxn.fromJson(row(unlocked: true, status: 'COMPLETED')).state, PaymentTxnState.paid);
    expect(PaymentTxn.fromJson(row(status: 'COMPLETED')).state, PaymentTxnState.paidNotUnlocked);
    expect(PaymentTxn.fromJson(row(status: 'FAILED')).state, PaymentTxnState.failed);
    expect(PaymentTxn.fromJson(row(status: 'REJECTED')).state, PaymentTxnState.failed);
    expect(PaymentTxn.fromJson(row()).state, PaymentTxnState.pending);
  });

  test('formatTzs groups thousands', () {
    expect(formatTzs(0), '0');
    expect(formatTzs(999), '999');
    expect(formatTzs(5000), '5,000');
    expect(formatTzs(1234567), '1,234,567');
  });
}
