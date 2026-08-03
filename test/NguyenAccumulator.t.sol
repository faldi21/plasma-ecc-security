// SPDX-License-Identifier: MIT
pragma solidity ^0.8.30;

import "forge-std/Test.sol";
import "../src/libraries/NguyenAccumulator.sol";

/**
 * @title NguyenAccumulatorTest
 * @dev Jalur B — proves the pairing-based accumulator's verifyMembership
 * is correct against externally-computed test vectors (via noble-curves,
 * an audited BN254 implementation — NOT reimplemented curve math), and that
 * it rejects tampered witnesses/elements.
 *
 * Test vectors: secret s=12345, elements e1=111, e2=222.
 *   E = (e1+s)*(e2+s) mod r,  A = E*G1
 *   witness(e1) = (e2+s)*G1   (Pi_{i!=1}(x_i+s) with only 2 elements)
 *   witness(e2) = (e1+s)*G1
 *   srsG2S = s*G2
 * Computed via the noble-curves bn254 module (an audited elliptic-curve
 * library) in a one-off Node script — see conversation/commit notes for the
 * exact script. These are NOT invented numbers; they come from a real
 * implementation independent of the Solidity code under test.
 */
contract NguyenAccumulatorTest is Test {
    // A = (111+12345)*(222+12345)*G1
    NguyenAccumulator.G1Point A = NguyenAccumulator.G1Point(
        7936826069655582996308443744151338855164258781842825219421338878301638197646,
        2174398139397231864086606674887927130192421374174480802169821945010290360485
    );

    // witness for e1=111 is (222+12345)*G1
    NguyenAccumulator.G1Point w1 = NguyenAccumulator.G1Point(
        2124246320632848971931231132521984816779623604554574779824955816684011797306,
        8872275262685961199084114338095138698695265443727990815096397300924129534732
    );

    // witness for e2=222 is (111+12345)*G1
    NguyenAccumulator.G1Point w2 = NguyenAccumulator.G1Point(
        16476879567147371365684025859557277795414994999817747761338328190546586648805,
        1073098318036118346787856480999698660517941655312077384035250674382620664669
    );

    // srsG2S = s*G2 with s=12345 (public setup parameter; s itself stays secret)
    NguyenAccumulator.G2Point srsG2S = NguyenAccumulator.G2Point(
        448602512351820053537578350330943944299093775480635140124264317645075730570,
        3192987715530305580946656034371093193867421631544099513284129268236929013789,
        3049665309719187264176258658325297011616596223981498538539541783749822515442,
        13584593069657188777564781531889207910929617773138379471284502551228322987148
    );

    uint256 constant E1 = 111;
    uint256 constant E2 = 222;

    function testVerifyMembership_GenuineElement1Passes() public view {
        assertTrue(NguyenAccumulator.verifyMembership(w1, E1, A, srsG2S));
    }

    function testVerifyMembership_GenuineElement2Passes() public view {
        assertTrue(NguyenAccumulator.verifyMembership(w2, E2, A, srsG2S));
    }

    /// @dev Structural correctness check: swapping which witness goes with
    /// which element must fail — proves the check actually binds witness to
    /// element (not just "is this any valid-looking point").
    function testVerifyMembership_MismatchedWitnessFails() public view {
        assertFalse(NguyenAccumulator.verifyMembership(w1, E2, A, srsG2S));
        assertFalse(NguyenAccumulator.verifyMembership(w2, E1, A, srsG2S));
    }

    /// @dev An element that was never in the accumulated set at all must fail,
    /// even when paired with an otherwise-genuine witness.
    function testVerifyMembership_UncommittedElementFails() public view {
        assertFalse(NguyenAccumulator.verifyMembership(w1, 999, A, srsG2S));
    }

    /// @dev The one forgery anyone (without `s`) could try against an ECC-style
    /// additive accumulator is "reuse the accumulator value itself as if it
    /// were a witness". Here that trivially fails, since this scheme requires
    /// a genuine pairing relation, not simple point arithmetic.
    function testVerifyMembership_NaiveForgeryFails() public view {
        assertFalse(NguyenAccumulator.verifyMembership(A, E1, A, srsG2S));
    }

    function testG1NegateRoundTrip() public view {
        NguyenAccumulator.G1Point memory negA = NguyenAccumulator.g1Negate(A);
        NguyenAccumulator.G1Point memory shouldBeZero = NguyenAccumulator.g1Add(A, negA);
        assertEq(shouldBeZero.x, 0);
        assertEq(shouldBeZero.y, 0);
    }
}
