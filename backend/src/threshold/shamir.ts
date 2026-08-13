/**
 * Shamir secret sharing over the BN254 scalar field Fr — the field the
 * Nguyen accumulator's trapdoor `s` and accumulated elements already live
 * in (see NguyenAccumulatorService.ts). Used by threshold/committee.ts to
 * build the threshold-custody experiment in
 * docs/threshold-custody-production-roadmap.md (Phase 1/2, semi-honest
 * honest-majority scope only — no VSS complaint mechanism, no malicious
 * security).
 */
import { bn254 } from '@noble/curves/bn254';

const Fr = bn254.fields.Fr;

export type Scalar = bigint;

/** A uniformly random element of Fr, same technique NguyenAccumulatorService
 * uses to generate its trapdoor `s`. */
export function randomScalar(): Scalar {
  return Fr.fromBytes(bn254.utils.randomPrivateKey());
}

function evalPoly(coeffs: Scalar[], x: Scalar): Scalar {
  let acc = 0n;
  for (let i = coeffs.length - 1; i >= 0; i--) {
    acc = Fr.add(Fr.mul(acc, x), coeffs[i]);
  }
  return acc;
}

/**
 * Shamir-shares `secret` into `n` shares at x = 1..n using a random
 * degree-(t-1) polynomial: any `t` shares reconstruct the secret, and any
 * `t-1` or fewer reveal nothing about it (information-theoretically).
 */
export function shamirShare(secret: Scalar, n: number, t: number): Scalar[] {
  const coeffs: Scalar[] = [secret];
  for (let i = 1; i < t; i++) coeffs.push(randomScalar());

  const shares: Scalar[] = [];
  for (let x = 1; x <= n; x++) shares.push(evalPoly(coeffs, BigInt(x)));
  return shares;
}

/** Lagrange coefficients for reconstructing f(0) from shares at points `xs`. */
export function lagrangeCoefficientsAtZero(xs: Scalar[]): Scalar[] {
  return xs.map((xi, i) => {
    let num = 1n;
    let den = 1n;
    xs.forEach((xj, j) => {
      if (i === j) return;
      num = Fr.mul(num, xj);
      den = Fr.mul(den, Fr.sub(xj, xi));
    });
    return Fr.mul(num, Fr.inv(den));
  });
}

/**
 * Reconstructs f(0) from (x, y) shares. NEVER call this as part of the
 * committee protocol itself — it defeats the entire point (any party who
 * could call this could reconstruct `s`). It exists only for: (a) local
 * self-checks in threshold-committee-poc.ts, and (b) generating a
 * test-fixture constant for the Foundry harness, exactly the same
 * pragmatic role the single-operator `S` constant plays in
 * test/RootChainUTXONguyenExit.t.sol — see that file's docstring.
 */
export function reconstruct(xs: Scalar[], ys: Scalar[]): Scalar {
  const coeffs = lagrangeCoefficientsAtZero(xs);
  return ys.reduce((acc, y, i) => Fr.add(acc, Fr.mul(y, coeffs[i])), 0n);
}
