// SPDX-License-Identifier: MIT
pragma solidity ^0.8.30;

import "forge-std/Test.sol";
import "../src/RootChainUTXONguyen.sol";
import "../src/PlasmaToken.sol";
import "../src/libraries/NguyenAccumulator.sol";

/**
 * @title RootChainUTXONguyenThresholdWitness*Test
 * @dev "Opsi 1" experiment from
 * docs/threshold-custody-production-roadmap.md: proves that
 * RootChainUTXONguyen's on-chain verification (unchanged from the
 * single-operator deployment — see RootChainUTXONguyenExit.t.sol) accepts
 * an `srsG2S` and a witness produced by a THRESHOLD COMMITTEE, where no
 * party ever held the trapdoor `s` whole — across the same four
 * configurations (2-of-3, 3-of-5, 4-of-7, 5-of-9) the Python prototype in
 * draft paper v12 Section 5 benchmarked, so the on-chain validation below
 * covers the same scope as that latency benchmark.
 *
 * Fixture provenance (all 4 contracts below): every constant was printed
 * by backend/src/scripts/threshold-committee-poc.ts, which, per
 * configuration:
 *   1. Runs a real Pedersen-style DKG (Shamir shares of s across n
 *      simulated parties, srsG2S = sum of per-dealer Feldman G2
 *      commitments — s itself never combined).
 *   2. Validates the general mask-open-unmask MPC inversion protocol
 *      against a genuinely committee-multiplied 2-element accumulator
 *      (asserts PASS before printing anything below — all 4 configs
 *      passed this self-check).
 *   3. Only THEN reconstructs S_HARNESS_ONLY — solely so this Solidity
 *      test can replicate the "(x1+s)" arithmetic for a UTXO id that's
 *      only known once deposit() runs on-chain (same pragmatic compromise
 *      RootChainUTXONguyenExit.t.sol already documents for its own `S`).
 *      This reconstruction happens strictly after step 2 already proved
 *      the committee protocol works without it.
 *
 * See RootChainUTXONguyenExit.t.sol's docstring for the two-element
 * accumulator identity this reuses:
 *   witness(x1) = (X2+s)*G1              -- independent of x1, precomputed by the committee
 *   accumulatorValue = (x1+s) * witness(x1)  -- computed on-chain once x1 is known
 */
abstract contract RootChainUTXONguyenThresholdWitnessBase is Test {
    RootChainUTXONguyen public rootChain;
    PlasmaToken public token;

    address public operator = address(0x1);
    address public user1 = address(0x2);

    uint256 constant X2 = 54321;

    function _setUpWith(NguyenAccumulator.G2Point memory srsG2S) internal {
        rootChain = new RootChainUTXONguyen(operator, srsG2S, false);
        token = new PlasmaToken("Test Token", "TEST", 1_000_000 * 10 ** 18);
        token.transfer(user1, 1000 * 10 ** 18);
    }

    function _deposit(address user, uint256 amount) internal returns (bytes32 utxoId) {
        vm.startPrank(user);
        token.approve(address(rootChain), amount);
        utxoId = rootChain.deposit(address(token), amount);
        vm.stopPrank();
    }
}

/// @dev 2-of-3 honest-majority committee (n=3, t=2).
contract RootChainUTXONguyenThresholdWitness_2of3Test is RootChainUTXONguyenThresholdWitnessBase {
    uint256 constant S_HARNESS_ONLY =
        10588923552322646485620433038138576114350275217572689817055819764131058492485;

    NguyenAccumulator.G1Point W1_FIXED = NguyenAccumulator.G1Point(
        6296666432860428369571371896957706695002384930752745084174039810233507421521,
        10819235457228623081748515789965230080916758545969670370900161316620587099534
    );

    NguyenAccumulator.G2Point SRS_G2_S = NguyenAccumulator.G2Point(
        13919681071168532765466725385652819622889954761383530178454769711194648120796,
        18451889005060953581121525758053990121460890417570770816288144437134279148454,
        74411051893083653878557972103067320874443372517847754663745632184698881076,
        8335661938860537904083465753149316859758202236739003263598713405020956748317
    );

    function setUp() public {
        _setUpWith(SRS_G2_S);
    }

    function _accumulatorFor(bytes32 utxoId) internal view returns (NguyenAccumulator.G1Point memory) {
        uint256 x1 = uint256(utxoId);
        return NguyenAccumulator.g1ScalarMul(W1_FIXED, x1 + S_HARNESS_ONLY);
    }

    function testStartExit_SucceedsWithCommitteeProducedWitness() public {
        bytes32 utxoId = _deposit(user1, 100 * 10 ** 18);
        NguyenAccumulator.G1Point memory accVal = _accumulatorFor(utxoId);

        vm.prank(operator);
        rootChain.submitBlock(accVal, 1);
        uint256 blockNumber = rootChain.currentPlasmaBlock();

        vm.prank(user1);
        rootChain.startExit(utxoId, blockNumber, W1_FIXED);

        (bool canExit, ) = rootChain.canExit(utxoId);
        assertFalse(canExit, "utxo should now have a pending exit");
    }

    function testStartExit_RevertsOnMismatchedWitness() public {
        bytes32 realUtxo = _deposit(user1, 100 * 10 ** 18);
        bytes32 otherUtxo = _deposit(user1, 50 * 10 ** 18);
        NguyenAccumulator.G1Point memory accVal = _accumulatorFor(realUtxo);

        vm.prank(operator);
        rootChain.submitBlock(accVal, 1);
        uint256 blockNumber = rootChain.currentPlasmaBlock();

        vm.prank(user1);
        vm.expectRevert("Invalid membership proof");
        rootChain.startExit(otherUtxo, blockNumber, W1_FIXED);
    }
}

/// @dev 3-of-5 honest-majority committee (n=5, t=3).
contract RootChainUTXONguyenThresholdWitness_3of5Test is RootChainUTXONguyenThresholdWitnessBase {
    uint256 constant S_HARNESS_ONLY =
        250162740699794384535488300137816803748393990018830137928830476532800593352;

    NguyenAccumulator.G1Point W1_FIXED = NguyenAccumulator.G1Point(
        6093214643351804742917706702882943530879540731665664019794651464793087084760,
        14840906053536748385850659231074378938694219227500702986288098636817570839761
    );

    NguyenAccumulator.G2Point SRS_G2_S = NguyenAccumulator.G2Point(
        16023919061062524442531556720054412440013859034145549527307914263488861827913,
        9171111159137481654936125031988550265879643712943576707043183825694708615515,
        18226541885403587111138172720827587926266337641936554708505462891488630473307,
        1346397605918686885796755175828079159800707239190936942991800712501185731020
    );

    function setUp() public {
        _setUpWith(SRS_G2_S);
    }

    function _accumulatorFor(bytes32 utxoId) internal view returns (NguyenAccumulator.G1Point memory) {
        uint256 x1 = uint256(utxoId);
        return NguyenAccumulator.g1ScalarMul(W1_FIXED, x1 + S_HARNESS_ONLY);
    }

    function testStartExit_SucceedsWithCommitteeProducedWitness() public {
        bytes32 utxoId = _deposit(user1, 100 * 10 ** 18);
        NguyenAccumulator.G1Point memory accVal = _accumulatorFor(utxoId);

        vm.prank(operator);
        rootChain.submitBlock(accVal, 1);
        uint256 blockNumber = rootChain.currentPlasmaBlock();

        vm.prank(user1);
        rootChain.startExit(utxoId, blockNumber, W1_FIXED);

        (bool canExit, ) = rootChain.canExit(utxoId);
        assertFalse(canExit, "utxo should now have a pending exit");
    }

    function testStartExit_RevertsOnMismatchedWitness() public {
        bytes32 realUtxo = _deposit(user1, 100 * 10 ** 18);
        bytes32 otherUtxo = _deposit(user1, 50 * 10 ** 18);
        NguyenAccumulator.G1Point memory accVal = _accumulatorFor(realUtxo);

        vm.prank(operator);
        rootChain.submitBlock(accVal, 1);
        uint256 blockNumber = rootChain.currentPlasmaBlock();

        vm.prank(user1);
        vm.expectRevert("Invalid membership proof");
        rootChain.startExit(otherUtxo, blockNumber, W1_FIXED);
    }
}

/// @dev 4-of-7 honest-majority committee (n=7, t=4).
contract RootChainUTXONguyenThresholdWitness_4of7Test is RootChainUTXONguyenThresholdWitnessBase {
    uint256 constant S_HARNESS_ONLY =
        10707133841485754476959232061103823437803646053349548806389152356663095067740;

    NguyenAccumulator.G1Point W1_FIXED = NguyenAccumulator.G1Point(
        9358780063058130607223674959773120725092336436694878062693726421241450922222,
        17362285322713628740623836647860896685218486474488183252043764113553023672008
    );

    NguyenAccumulator.G2Point SRS_G2_S = NguyenAccumulator.G2Point(
        15047348406815893565958179443543871764759540378943372743323173079664821375744,
        20839132134388242650502010627024916122098882744339440532063582369465474666022,
        12877867240006951507636892788785036020862015642182762373309012864532595466148,
        10585823585694493360043257881005669767961652096894317753342915616601583964746
    );

    function setUp() public {
        _setUpWith(SRS_G2_S);
    }

    function _accumulatorFor(bytes32 utxoId) internal view returns (NguyenAccumulator.G1Point memory) {
        uint256 x1 = uint256(utxoId);
        return NguyenAccumulator.g1ScalarMul(W1_FIXED, x1 + S_HARNESS_ONLY);
    }

    function testStartExit_SucceedsWithCommitteeProducedWitness() public {
        bytes32 utxoId = _deposit(user1, 100 * 10 ** 18);
        NguyenAccumulator.G1Point memory accVal = _accumulatorFor(utxoId);

        vm.prank(operator);
        rootChain.submitBlock(accVal, 1);
        uint256 blockNumber = rootChain.currentPlasmaBlock();

        vm.prank(user1);
        rootChain.startExit(utxoId, blockNumber, W1_FIXED);

        (bool canExit, ) = rootChain.canExit(utxoId);
        assertFalse(canExit, "utxo should now have a pending exit");
    }

    function testStartExit_RevertsOnMismatchedWitness() public {
        bytes32 realUtxo = _deposit(user1, 100 * 10 ** 18);
        bytes32 otherUtxo = _deposit(user1, 50 * 10 ** 18);
        NguyenAccumulator.G1Point memory accVal = _accumulatorFor(realUtxo);

        vm.prank(operator);
        rootChain.submitBlock(accVal, 1);
        uint256 blockNumber = rootChain.currentPlasmaBlock();

        vm.prank(user1);
        vm.expectRevert("Invalid membership proof");
        rootChain.startExit(otherUtxo, blockNumber, W1_FIXED);
    }
}

/// @dev 5-of-9 honest-majority committee (n=9, t=5).
contract RootChainUTXONguyenThresholdWitness_5of9Test is RootChainUTXONguyenThresholdWitnessBase {
    uint256 constant S_HARNESS_ONLY =
        16191264238617397987082399700269193773695013611954880969954358346976562700153;

    NguyenAccumulator.G1Point W1_FIXED = NguyenAccumulator.G1Point(
        7901313084239626208980674581662937517332201680521381070682854910531088035605,
        847121373363746619013719875240140105896774501079123700558832440137129833386
    );

    NguyenAccumulator.G2Point SRS_G2_S = NguyenAccumulator.G2Point(
        21087956343321741105637064805039069190228864713802100566183908601841258560565,
        21300601836922270963763666713857315910712853091298583039420646154044235338260,
        3839244209678423279215751500686128465699032049641765845806461277494666564839,
        2086423438864366404733899821488410669041852784081237178875757162777532265041
    );

    function setUp() public {
        _setUpWith(SRS_G2_S);
    }

    function _accumulatorFor(bytes32 utxoId) internal view returns (NguyenAccumulator.G1Point memory) {
        uint256 x1 = uint256(utxoId);
        return NguyenAccumulator.g1ScalarMul(W1_FIXED, x1 + S_HARNESS_ONLY);
    }

    function testStartExit_SucceedsWithCommitteeProducedWitness() public {
        bytes32 utxoId = _deposit(user1, 100 * 10 ** 18);
        NguyenAccumulator.G1Point memory accVal = _accumulatorFor(utxoId);

        vm.prank(operator);
        rootChain.submitBlock(accVal, 1);
        uint256 blockNumber = rootChain.currentPlasmaBlock();

        vm.prank(user1);
        rootChain.startExit(utxoId, blockNumber, W1_FIXED);

        (bool canExit, ) = rootChain.canExit(utxoId);
        assertFalse(canExit, "utxo should now have a pending exit");
    }

    function testStartExit_RevertsOnMismatchedWitness() public {
        bytes32 realUtxo = _deposit(user1, 100 * 10 ** 18);
        bytes32 otherUtxo = _deposit(user1, 50 * 10 ** 18);
        NguyenAccumulator.G1Point memory accVal = _accumulatorFor(realUtxo);

        vm.prank(operator);
        rootChain.submitBlock(accVal, 1);
        uint256 blockNumber = rootChain.currentPlasmaBlock();

        vm.prank(user1);
        vm.expectRevert("Invalid membership proof");
        rootChain.startExit(otherUtxo, blockNumber, W1_FIXED);
    }
}
