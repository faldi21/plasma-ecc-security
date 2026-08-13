/**
 * Semi-honest, honest-majority threshold-custody committee primitives —
 * the "opsi 1" experiment from docs/threshold-custody-production-roadmap.md:
 * validate that a committee can produce srsG2S and Nguyen-accumulator
 * witnesses WITHOUT any party ever holding the trapdoor `s` whole, and that
 * the resulting witness still satisfies the real, deployed
 * NguyenAccumulator.verifyMembership pairing check.
 *
 * Scope explicitly matches Phase 0 of the roadmap ("prototype is
 * semi-honest"): this is a single Node process simulating n parties, not a
 * real network, and it has no VSS complaint/blame protocol. It IS a real
 * Shamir secret-sharing + Pedersen-style DKG + BGW-style masked-multiply
 * protocol — not a shortcut that skips the cryptography, just a shortcut
 * that skips adversarial robustness and networking (roadmap Phases 1-4).
 */
import { bn254 } from '@noble/curves/bn254';
import { Scalar, randomScalar, shamirShare, lagrangeCoefficientsAtZero } from './shamir.js';

const Fr = bn254.fields.Fr;
const G1 = bn254.G1.ProjectivePoint;
const G2 = bn254.G2.ProjectivePoint;
type G1Point = InstanceType<typeof G1>;
type G2Point = InstanceType<typeof G2>;

export interface CommitteeConfig {
  n: number;
  /** Reconstruction threshold. Honest-majority BGW multiplication needs
   * n >= 2t - 1 (every local product lands on a degree 2(t-1) polynomial,
   * which needs 2t-1 points to interpolate). */
  t: number;
}

export function assertHonestMajority(cfg: CommitteeConfig): void {
  if (cfg.n < 2 * cfg.t - 1) {
    throw new Error(
      `honest-majority bound violated: need n >= 2t-1 (got n=${cfg.n}, t=${cfg.t})`
    );
  }
}

const partyXs = (n: number): Scalar[] => Array.from({ length: n }, (_, i) => BigInt(i + 1));

export interface JointSharing {
  /** shares[i] is party (i+1)'s share of the sum of all n dealers' secrets. */
  shares: Scalar[];
  /** Each dealer's own private random contribution. In a real deployment
   * this array would never exist in one place — each dealer keeps only its
   * own entry. It's collected here purely because this module simulates
   * all n parties inside one process; see file-level docs. */
  dealerContributions: Scalar[];
}

/**
 * Joint Random Secret Sharing (JRSS): each of the n parties independently
 * deals a random degree-(t-1) Shamir sharing of its own fresh random
 * scalar; every party then locally sums the n shares it received (one per
 * dealer). By linearity of Shamir sharing, this is itself a valid
 * degree-(t-1) sharing of the SUM of the n dealers' secrets — with no
 * interaction, reconstruction, or multiplication required. This is the
 * standard non-interactive building block behind Pedersen DKG and mask
 * generation for mask-open-unmask protocols.
 */
export function jointRandomSharing(cfg: CommitteeConfig): JointSharing {
  assertHonestMajority(cfg);
  const dealerContributions: Scalar[] = [];
  const finalShares: Scalar[] = new Array(cfg.n).fill(0n);

  for (let dealer = 0; dealer < cfg.n; dealer++) {
    const contribution = randomScalar();
    dealerContributions.push(contribution);
    const dealtShares = shamirShare(contribution, cfg.n, cfg.t);
    for (let recipient = 0; recipient < cfg.n; recipient++) {
      finalShares[recipient] = Fr.add(finalShares[recipient], dealtShares[recipient]);
    }
  }

  return { shares: finalShares, dealerContributions };
}

export interface DkgResult {
  /** shares[i] is party (i+1)'s share of the trapdoor s. No party (and, if
   * this were split across processes, no observer) ever sees `s` itself. */
  shares: Scalar[];
  /** Public setup parameter srsG2S = s*G2 — the value RootChainUTXONguyen's
   * constructor takes in place of a single operator's derived parameter. */
  srsG2S: G2Point;
}

/**
 * Pedersen-style DKG-lite for the trapdoor `s`. Mechanically identical to
 * jointRandomSharing, but each dealer's contribution is also committed to
 * G2 (Feldman commitment) and the commitments are summed publicly:
 *   s*G2 = (sum_k s^(k)) * G2 = sum_k (s^(k) * G2)
 * so srsG2S is derived without any party's contribution ever being
 * combined as a scalar with another's — only as points, which reveals
 * nothing under the discrete-log assumption.
 */
export function runDkgForS(cfg: CommitteeConfig): DkgResult {
  const { shares, dealerContributions } = jointRandomSharing(cfg);
  let srsG2S = G2.ZERO;
  for (const contribution of dealerContributions) {
    srsG2S = srsG2S.add(G2.BASE.multiply(contribution));
  }
  return { shares, srsG2S };
}

/**
 * BGW-style shared multiplication with IMMEDIATE opening: each party
 * locally multiplies its two input shares (the product lands on a degree
 * <= 2(t-1) polynomial, since it's the product of two degree-(t-1)
 * polynomials), then all n local products are Lagrange-interpolated at 0
 * to recover a*b in the clear. Requires n >= 2t-1 points to correctly
 * interpolate that higher-degree polynomial.
 *
 * Only call this when revealing a*b is intentional and safe — e.g. the
 * masked value in mask-open-unmask, where one factor is a fresh random
 * mask. Never call it on two secret shares whose product must stay hidden.
 */
export function openMul(cfg: CommitteeConfig, aShares: Scalar[], bShares: Scalar[]): Scalar {
  assertHonestMajority(cfg);
  const localProducts = aShares.map((a, i) => Fr.mul(a, bShares[i]));
  const coeffs = lagrangeCoefficientsAtZero(partyXs(cfg.n));
  return localProducts.reduce((acc, p, i) => Fr.add(acc, Fr.mul(p, coeffs[i])), 0n);
}

/**
 * Adds a PUBLIC constant to every share. Valid because shifting a
 * polynomial's constant term by `publicConst` shifts every evaluation
 * (i.e. every party's share) by the same amount — the result is a valid
 * share set for (secret + publicConst) at the same x-points, with no
 * interaction needed.
 */
export function addPublicConstant(shares: Scalar[], publicConst: Scalar): Scalar[] {
  return shares.map((s) => Fr.add(s, publicConst));
}

/**
 * Combines n per-party G1 points — each assumed to be
 * (party's local share of some secret scalar) * (a PUBLIC point) — into
 * the single point (the shared scalar) * (that public point), via
 * Lagrange interpolation at 0. The shared scalar is never computed, only
 * this point is.
 */
export function lagrangeCombineG1(cfg: CommitteeConfig, points: G1Point[]): G1Point {
  const coeffs = lagrangeCoefficientsAtZero(partyXs(cfg.n));
  let acc = points[0].multiply(coeffs[0]);
  for (let i = 1; i < points.length; i++) {
    acc = acc.add(points[i].multiply(coeffs[i]));
  }
  return acc;
}
