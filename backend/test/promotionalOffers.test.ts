import test from 'node:test';
import assert from 'node:assert/strict';
import {
  extractOfferIdFromPlanId,
  offerPlanId,
  serializeOffer,
} from '../dist/services/promotionalOffers.js';
import type { PromotionalOfferRow } from '../src/services/promotionalOffers.ts';

function makeRow(overrides: Partial<PromotionalOfferRow> = {}): PromotionalOfferRow {
  const now = Date.now();
  return {
    id: 'ofr_abc123',
    title: 'Ofa ya Bure Siku 3!',
    subtitle: 'Wahi sasa kabla nafasi hazijaisha',
    offer_type: 'free',
    discount_price_tzs: 0,
    original_price_tzs: 0,
    grant_duration_minutes: 4320,
    expires_at: new Date(now + 3600_000),
    max_claims: 50,
    claimed_count: 12,
    status: 'active',
    solid_color: '#1d4ed8',
    created_at: new Date(now - 60_000),
    closed_at: null,
    updated_at: new Date(now),
    ...overrides,
  };
}

test('serializeOffer computes remaining claims and uppercases solid color', () => {
  const now = Date.now();
  const dto = serializeOffer(makeRow(), now);
  assert.equal(dto.status, 'active');
  assert.equal(dto.remainingClaims, 38);
  assert.equal(dto.solidColor, '#1D4ED8');
  assert.equal(dto.grantDurationMinutes, 4320);
});

test('serializeOffer marks offer closed once claimed_count reaches max_claims', () => {
  const now = Date.now();
  const dto = serializeOffer(makeRow({ max_claims: 20, claimed_count: 20 }), now);
  assert.equal(dto.remainingClaims, 0);
  assert.equal(dto.status, 'closed');
});

test('serializeOffer marks offer expired once expires_at passes', () => {
  const now = Date.now();
  const dto = serializeOffer(makeRow({ expires_at: new Date(now - 1000) }), now);
  assert.equal(dto.status, 'expired');
});

test('offerPlanId and extractOfferIdFromPlanId round-trip cleanly', () => {
  const pid = offerPlanId('ofr_test99');
  assert.equal(pid, 'offer:ofr_test99');
  assert.equal(extractOfferIdFromPlanId(pid), 'ofr_test99');
  assert.equal(extractOfferIdFromPlanId('monthly'), null);
});
