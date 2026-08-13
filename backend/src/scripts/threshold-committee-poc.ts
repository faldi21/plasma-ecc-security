/**
 * Threshold-custody experiment ("opsi 1" from
 * docs/threshold-custody-production-roadmap.md): proves that a committee —
 * nobody ever holding the trapdoor `s` whole — can produce a srsG2S
 * parameter and a Nguyen-accumulator witness that satisfy the SAME on-chain
 * pairing check (NguyenAccumulator.verifyMembership) the existing
 * single-operator deployment already uses, unmodified. Run across the same
 * four configurations (2-of-3, 3-of-5, 4-of-7, 5-of-9) the Python prototype
 * in draft paper v12 Section 5 benchmarked, so the on-chain validation
 * covers the same scope as that latency benchmark, not just one config.
 *
 * Two independent things are validated here per configuration, in order:
 *
 *   1. The general mask-open-unmask MPC inversion protocol is correct:
 *      witness derived via full inversion of a genuinely
 *      committee-multiplied 2-element accumulator matches the value
 *      derived directly. This is the actual novel MPC machinery (roadmap
 *      Phase 3), and it's the part that would matter for accumulators with
 *      more than 2 elements, where the "other element becomes a public
 *      point" shortcut below doesn't apply.
 *   2. A concrete (srsG2S, witness) fixture pair is produced for
 *      test/RootChainUTXONguyenThresholdWitness.t.sol, reusing the same
 *      2-element identity trick test/RootChainUTXONguyenExit.t.sol already
 *      uses to handle a UTXO id that's only known at runtime:
 *        witness(x1) = (X2+s)*G1          -- independent of x1, precomputed
 *        accumulatorValue = (x1+s)*witness(x1)   -- computed once x1 is known
 *      `S` is reconstructed at the very end ONLY so the Foundry test can
 *      replicate step 2's `(x1+s)` arithmetic for a dynamic x1 inside
 *      Solidity — exactly the same harness compromise the existing test
 *      already makes and documents. It happens strictly after step 1 has
 *      already proven the committee protocol works without reconstructing
 *      `s` at all.
 *
 * Run with: npm run threshold:poc   (from backend/)
 */
import { bn254 } from '@noble/curves/bn254';
import {
  CommitteeConfig,
  runDkgForS,
  jointRandomSharing,
  openMul,
  addPublicConstant,
  lagrangeCombineG1,
} from '../threshold/committee.js';
import { reconstruct } from '../threshold/shamir.js';

const Fr = bn254.fields.Fr;
const G1 = bn254.G1.ProjectivePoint;

function solidityG1(label: string, p: ReturnType<typeof G1.BASE.multiply>) {
  const a = p.toAffine();
  console.log(`    // ${label}`);
  console.log(`    NguyenAccumulator.G1Point(`);
  console.log(`        ${a.x.toString()},`);
  console.log(`        ${a.y.toString()}`);
  console.log(`    );`);
}

function solidityG2(label: string, p: ReturnType<typeof bn254.G2.ProjectivePoint.BASE.multiply>) {
  const a = p.toAffine();
  console.log(`    // ${label}`);
  console.log(`    NguyenAccumulator.G2Point(`);
  console.log(`        ${a.x.c1.toString()},`);
  console.log(`        ${a.x.c0.toString()},`);
  console.log(`        ${a.y.c1.toString()},`);
  console.log(`        ${a.y.c0.toString()}`);
  console.log(`    );`);
}

/**
 * Same 4 committee configurations the Python prototype (draft paper v12,
 * Section 5) benchmarked — 2-of-3 through 5-of-9 — so the on-chain
 * validation done here covers the exact same scope, not just one config.
 * Each satisfies the honest-majority bound n >= 2t-1.
 */
const CONFIGS: { label: string; cfg: CommitteeConfig }[] = [
  { label: '2-of-3', cfg: { n: 3, t: 2 } },
  { label: '3-of-5', cfg: { n: 5, t: 3 } },
  { label: '4-of-7', cfg: { n: 7, t: 4 } },
  { label: '5-of-9', cfg: { n: 9, t: 5 } },
];

function runOneConfig(label: string, cfg: CommitteeConfig) {
  console.log(`\n=== Threshold committee ${label} (n=${cfg.n}, t=${cfg.t}) ===\n`);

  // ---- Phase 1: DKG for the trapdoor s -----------------------------------
  const { shares: sShares, srsG2S } = runDkgForS(cfg);
  console.log('Phase 1: DKG complete. No party (and no step below) has combined');
  console.log('the per-party shares into `s` yet.');

  // ---- Phase 2: validate the general mask-open-unmask inversion ---------
  // Build A = (X2+s)(X3+s)*G1 via a REAL shared multiplication (openMul),
  // then derive witness(X2) two independent ways and assert they match.
  const X2 = 54321n;
  const X3 = 13579n;

  const x2PlusS = addPublicConstant(sShares, X2);
  const x3PlusS = addPublicConstant(sShares, X3);

  const openedProduct = openMul(cfg, x2PlusS, x3PlusS); // (X2+s)(X3+s), safe/intended to open — this is exactly what accumulatorValue publishes on-chain
  const A = G1.BASE.multiply(openedProduct);

  // Direct route: (X3+s)*G1 via the linear "other factor is public" trick.
  const w3PartyPoints = x3PlusS.map((share) => G1.BASE.multiply(share));
  const directWitnessForX2 = lagrangeCombineG1(cfg, w3PartyPoints);

  // Inversion route: mask-open-unmask over the REAL shared value (X2+s).
  const { shares: rShares } = jointRandomSharing(cfg); // fresh joint random mask, independent of s
  const m = openMul(cfg, rShares, x2PlusS); // m = r*(X2+s) — safe to open, r hides (X2+s)
  const mInv = Fr.inv(m);
  const arPartyPoints = rShares.map((r) => A.multiply(r)); // share of A*r, as points
  const AR = lagrangeCombineG1(cfg, arPartyPoints); // = A*r
  const witnessViaInversion = AR.multiply(mInv); // = A*r*m^-1 = A*(X2+s)^-1

  const inversionMatches = witnessViaInversion.equals(directWitnessForX2);
  console.log(`Phase 2: mask-open-unmask inversion self-check: ${inversionMatches ? 'PASS' : 'FAIL'}`);
  if (!inversionMatches) {
    throw new Error(
      `[${label}] mask-open-unmask inversion produced a different witness than the direct route — aborting, fixture would be invalid`
    );
  }

  // ---- Phase 3: produce the fixture for the dynamic-x1 Foundry test -----
  const w1PartyPoints = x2PlusS.map((share) => G1.BASE.multiply(share));
  const W1 = lagrangeCombineG1(cfg, w1PartyPoints); // (X2+s)*G1, independent of the not-yet-known x1

  // Harness-only reconstruction — see file docstring. Never done above.
  const S = reconstruct(sShares.map((_, i) => BigInt(i + 1)), sShares);

  const solName = label.replace(/-/g, '').replace(/of/, 'of'); // e.g. "2of3"
  console.log(`\nPhase 3: fixture for RootChainUTXONguyenThresholdWitness_${solName}Test\n`);
  console.log(`  uint256 constant X2 = ${X2};`);
  console.log(`  uint256 constant S_HARNESS_ONLY = ${S};\n`);
  solidityG1('W1_FIXED', W1);
  console.log('');
  solidityG2('SRS_G2_S', srsG2S);
}

function main() {
  for (const { label, cfg } of CONFIGS) {
    runOneConfig(label, cfg);
  }
}

main();
