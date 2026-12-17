-- Promotional offers that only free or expired users can claim, with hard
-- claim limits, live expiry countdowns, and single solid-color theming.

CREATE TABLE IF NOT EXISTS promotional_offers (
  id TEXT PRIMARY KEY,
  title TEXT NOT NULL,
  subtitle TEXT NOT NULL DEFAULT '',
  offer_type TEXT NOT NULL CHECK (offer_type IN ('free', 'discount')),
  discount_price_tzs BIGINT NOT NULL DEFAULT 0,
  original_price_tzs BIGINT NOT NULL DEFAULT 0,
  grant_duration_minutes INT NOT NULL CHECK (grant_duration_minutes > 0),
  expires_at TIMESTAMPTZ NOT NULL,
  max_claims INT NOT NULL CHECK (max_claims > 0),
  claimed_count INT NOT NULL DEFAULT 0 CHECK (claimed_count >= 0),
  status TEXT NOT NULL DEFAULT 'active' CHECK (status IN ('active', 'closed', 'expired')),
  solid_color TEXT NOT NULL DEFAULT '#E63900',
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  closed_at TIMESTAMPTZ,
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now()
);

CREATE INDEX IF NOT EXISTS idx_promotional_offers_active
  ON promotional_offers (status, expires_at DESC, created_at DESC);

CREATE TABLE IF NOT EXISTS promotional_offer_claims (
  id BIGSERIAL PRIMARY KEY,
  offer_id TEXT NOT NULL REFERENCES promotional_offers(id) ON DELETE CASCADE,
  public_id TEXT NOT NULL,
  claim_type TEXT NOT NULL CHECK (claim_type IN ('free', 'discount')),
  order_id TEXT,
  amount_tzs BIGINT NOT NULL DEFAULT 0,
  premium_until_ms BIGINT NOT NULL,
  claimed_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  UNIQUE (offer_id, public_id)
);

CREATE INDEX IF NOT EXISTS idx_promotional_offer_claims_offer
  ON promotional_offer_claims (offer_id, claimed_at DESC);
