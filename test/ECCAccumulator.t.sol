// SPDX-License-Identifier: MIT
pragma solidity ^0.8.30;

import "forge-std/Test.sol";
import "../src/libraries/ECCAccumulator.sol";

/**
 * @title ECCAccumulatorForgeryTest
 * @dev Section III proof-of-concept for the paper: the additive ECC
 * accumulator `A = (1+Σeᵢ)·G` provides no real membership guarantee.
 * `verify()` only checks the linear relation `witness + element·G == A`,
 * so the formula that computes a LEGITIMATE witness for a real member
 * (`w = A - element·G`) is the exact same formula an attacker uses to
 * FORGE a witness for a non-member. There is no secret trapdoor and no
 * hard problem to solve — anyone who can read the public accumulator
 * value `A` can produce a passing witness for any element, accumulated or
 * not.
 *
 * Contrast with test/NguyenAccumulator.t.sol::testVerifyMembership_NaiveForgeryFails,
 * which runs the identical attack pattern against the sound pairing-based
 * scheme and asserts it fails — same attack shape, opposite (correct)
 * outcome, once a secret trapdoor is introduced.
 */
contract ECCAccumulatorForgeryTest is Test {
    using ECCAccumulator for ECCAccumulator.Accumulator;

    ECCAccumulator.Accumulator private acc;

    function setUp() public {
        acc.initialize();
        acc.add(keccak256("utxo-1"));
        acc.add(keccak256("utxo-2"));
        acc.add(keccak256("utxo-3"));
    }

    /// @dev Sanity check: the scheme does work for the honest case it was
    /// designed for, before we show it also "works" for the case it must
    /// NOT accept.
    function testVerify_SucceedsForGenuineMember() public view {
        bytes32 member = keccak256("utxo-2");
        assertTrue(acc.verify(member, _witnessFor(member)));
    }

    /// @dev THE CORE SECTION III CLAIM: `nonMember` was never passed to
    /// `add()` — it is not, and was never, in the accumulated set — yet
    /// `verify()` accepts it, using a witness computed by the exact same
    /// one-line formula as the honest case above (`w' = A - e'*G`), with
    /// no knowledge beyond the public accumulator value `A`.
    function testVerify_ForgedWitnessSucceedsForArbitraryNonMember() public view {
        bytes32 nonMember = keccak256("never-deposited-utxo-9999");
        assertTrue(
            acc.verify(nonMember, _witnessFor(nonMember)),
            "vacuous accumulator: forged witness for a non-member must (and does) pass verification"
        );
    }

    /// @dev Same attack again, fuzzed over the element — reproducibility
    /// artifact showing this is not a coincidence tied to one chosen
    /// input: the scheme accepts a forged witness for literally any
    /// element, real or not.
    ///
    /// Excludes element ≡ 0 (mod N): `scalarMul(G, 0)` returns the library's
    /// point-at-infinity sentinel `Point(0,0)` exactly (ECCAccumulator.sol
    /// pointAdd lines 95-96 special-case this exact value). `_witnessFor`'s
    /// negation step below then computes `Point(0, P - 0) = Point(0, P)` —
    /// numerically congruent to `(0,0) mod P` but NOT the literal `(0,0)`
    /// value `pointAdd` checks for, so it falls through to the generic
    /// chord-slope addition formula instead of the identity shortcut. That
    /// formula treats `(0, P)` as if it were a real affine curve point
    /// (which it is not — 0² ≠ 0³+7 mod P), so the result is NOT the
    /// expected `acc.value`, and the forgery assertion legitimately fails.
    /// This is an edge case in this test's own negation trick at the single
    /// point where the "element" maps to the curve's identity element, not
    /// a weakening of the Section III claim: every element a backend ever
    /// accumulates is a keccak256 output, which is never congruent to 0 mod
    /// the secp256k1 order N (probability ~2^-130, not a real occurrence).
    function testVerify_ForgedWitnessSucceedsForAnyElementWhatsoever(bytes32 arbitraryElement) public view {
        vm.assume(uint256(arbitraryElement) % ECCAccumulator.N != 0);
        assertTrue(acc.verify(arbitraryElement, _witnessFor(arbitraryElement)));
    }

    /// @dev w' = A - e*G, i.e. A + (-e)*G. This single formula is BOTH how
    /// a legitimate witness is derived for a real member AND how an
    /// attacker forges one for a non-member — the accumulator has no way
    /// to tell the two apart, because membership was never actually
    /// checked, only a linear algebraic relation.
    function _witnessFor(bytes32 element) internal view returns (ECCAccumulator.Point memory) {
        ECCAccumulator.Point memory a = acc.getValue();
        ECCAccumulator.Point memory elementPoint = ECCAccumulator.scalarMul(
            ECCAccumulator.Point(ECCAccumulator.GX, ECCAccumulator.GY),
            uint256(element)
        );
        ECCAccumulator.Point memory negElementPoint = ECCAccumulator.Point(
            elementPoint.x,
            ECCAccumulator.P - elementPoint.y
        );
        return ECCAccumulator.pointAdd(a, negElementPoint);
    }
}
