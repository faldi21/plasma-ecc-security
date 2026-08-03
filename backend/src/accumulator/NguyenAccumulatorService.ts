import { bn254 } from '@noble/curves/bn254';
import type { Hex } from 'viem';

const G1 = bn254.G1.ProjectivePoint;
const G2 = bn254.G2.ProjectivePoint;
const Fr = bn254.fields.Fr;

export interface G1PointHex {
  x: Hex;
  y: Hex;
}

/// Field ordering matches NguyenAccumulator.sol's G2Point struct / the EVM
/// ecPairing precompile's expected calldata layout: (x1, x0, y1, y0), i.e.
/// (imaginary coefficient, real part) per coordinate — verified empirically
/// against a live EVM, see NguyenAccumulator.sol docs.
export interface G2PointHex {
  x1: Hex;
  x0: Hex;
  y1: Hex;
  y0: Hex;
}

export interface SerializedNguyenAccumulatorState {
  /** Secret trapdoor `s`, hex-encoded. SENSITIVE — see class-level docs. */
  s: string;
  /** Cumulative product E = prod(x_i + s) mod r, hex-encoded. */
  cumulativeProduct: string;
  elements: string[];
}

function toHex32(n: bigint): Hex {
  return ('0x' + n.toString(16).padStart(64, '0')) as Hex;
}

function elementToScalar(element: Hex): bigint {
  return Fr.create(BigInt(element));
}

/**
 * Pairing-based (Nguyen) accumulator service — Jalur B of Paper 2.
 *
 * Holds the secret trapdoor `s` permanently (see the trust-model decision in
 * docs/paper2-security-qa.md / commit notes: the operator backend keeps `s`
 * forever, rather than a one-time trusted-setup-with-destruction). This is
 * the ONLY place `s` should ever exist — it must never be sent to a client,
 * logged, or embedded in any on-chain call. If it leaks, anyone who also
 * knows the (public) set of accumulated elements can forge witnesses for
 * elements that were never actually accumulated, exactly like the vacuous
 * ECC accumulator this scheme is meant to replace.
 *
 * NOTE: for this research prototype, `s` is persisted the same way private
 * keys already are in this codebase (plaintext, via serialize()/restore()).
 * A production deployment should use a proper secret manager/HSM instead.
 */
export class NguyenAccumulatorService {
  private s: bigint;
  /** E = prod(x_i + s) mod r. Starts at 1 (empty product / empty set). */
  private cumulativeProduct: bigint;
  private readonly elements: Set<Hex>;

  /**
   * @param existingSecretS Restore an existing secret (e.g. from persisted
   * state) instead of generating a new one. Passing a fixed `s` across
   * restarts is required — a freshly-generated `s` would invalidate every
   * witness/accumulatorValue relationship already published on-chain.
   */
  constructor(existingSecretS?: Hex) {
    if (existingSecretS) {
      this.s = Fr.create(BigInt(existingSecretS));
    } else {
      this.s = Fr.fromBytes(bn254.utils.randomPrivateKey());
    }
    this.cumulativeProduct = 1n;
    this.elements = new Set();
  }

  /**
   * Public setup parameter srsG2S = s*G2. Safe to publish on-chain (once, at
   * RootChainUTXONguyen deployment) — reveals nothing about `s` under the
   * discrete log assumption. This is NOT the secret; `s` itself never leaves
   * this class.
   */
  public getSrsG2S(): G2PointHex {
    const p = G2.BASE.multiply(this.s).toAffine();
    return {
      x1: toHex32(p.x.c1),
      x0: toHex32(p.x.c0),
      y1: toHex32(p.y.c1),
      y0: toHex32(p.y.c0),
    };
  }

  /**
   * Add a new element to the accumulator.
   * @returns true if inserted, false if already present.
   */
  public add(element: Hex): boolean {
    if (this.elements.has(element)) {
      return false;
    }
    const x = elementToScalar(element);
    this.cumulativeProduct = Fr.mul(this.cumulativeProduct, Fr.add(x, this.s));
    this.elements.add(element);
    return true;
  }

  /** Current accumulator value A = E*G1, as a G1Point for submitBlock. */
  public getValue(): G1PointHex {
    const p = G1.BASE.multiply(this.cumulativeProduct).toAffine();
    return { x: toHex32(p.x), y: toHex32(p.y) };
  }

  /**
   * Generate a witness for `element` against the CURRENT accumulator value.
   * witness = (E / (element+s) mod r) * G1 = prod_{i != element}(x_i+s) * G1
   */
  public generateWitness(element: Hex): G1PointHex {
    if (!this.elements.has(element)) {
      throw new Error('Element not found in accumulator');
    }
    return this.computeWitnessForCumulativeProduct(element, this.cumulativeProduct);
  }

  /**
   * Compute a witness for `element` against a HISTORICAL cumulative product
   * (e.g. the value that was current when a specific L1 block was
   * submitted). Mirrors AccumulatorService.computeWitnessForAccumulator.
   *
   * `element` must genuinely have been a factor of `cumulativeProduct` (i.e.
   * accumulated before that snapshot was taken) for the result to satisfy
   * NguyenAccumulator.verifyMembership on-chain — this method does not (and
   * cannot) verify that itself; it's the caller's responsibility to pass a
   * consistent (element, cumulativeProduct) pair, same as the ECC service.
   */
  public computeWitnessForCumulativeProduct(element: Hex, cumulativeProduct: bigint): G1PointHex {
    const x = elementToScalar(element);
    const denom = Fr.add(x, this.s);
    if (Fr.is0(denom)) {
      throw new Error('Degenerate element: x + s == 0 mod r');
    }
    const witnessScalar = Fr.mul(cumulativeProduct, Fr.inv(denom));
    const p = G1.BASE.multiply(witnessScalar).toAffine();
    return { x: toHex32(p.x), y: toHex32(p.y) };
  }

  /** Current cumulative product E (mod r) — needed to snapshot per-block state. */
  public getCumulativeProduct(): bigint {
    return this.cumulativeProduct;
  }

  public has(element: Hex): boolean {
    return this.elements.has(element);
  }

  public size(): number {
    return this.elements.size;
  }

  public getElements(): Hex[] {
    return Array.from(this.elements.keys());
  }

  public serialize(): SerializedNguyenAccumulatorState {
    return {
      s: toHex32(this.s),
      cumulativeProduct: toHex32(this.cumulativeProduct),
      elements: Array.from(this.elements.keys()),
    };
  }

  public restore(state: SerializedNguyenAccumulatorState): void {
    this.s = Fr.create(BigInt(state.s));
    this.cumulativeProduct = Fr.create(BigInt(state.cumulativeProduct));
    this.elements.clear();
    for (const element of state.elements) {
      this.elements.add(element as Hex);
    }
  }
}

export default NguyenAccumulatorService;
