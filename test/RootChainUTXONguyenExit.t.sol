// SPDX-License-Identifier: MIT
pragma solidity ^0.8.30;

import "forge-std/Test.sol";
import "../src/RootChainUTXONguyen.sol";
import "../src/PlasmaToken.sol";
import "../src/libraries/NguyenAccumulator.sol";

/**
 * @title RootChainUTXONguyenExitTest
 * @dev Jalur B — proves the pairing-accumulator exit gate on
 * RootChainUTXONguyen is sound and produces O(1)-sized proofs (a single
 * G1Point, same size as the vacuous ECC witness in Paper 1).
 *
 * Test setup: secret s=99999 and a fixed second element x2=54321 are chosen
 * here to play the role of the operator's off-chain component (computed via
 * the noble-curves bn254 module — see commit notes for the exact script).
 * The real UTXO's element (x1) is only known at runtime (it's a dynamic
 * utxoId from deposit()), so instead of precomputing witnesses for it we
 * exploit the 2-element accumulator identity:
 *   witness(x1) = (x2+s)*G1              -- independent of x1, precomputed
 *   accumulatorValue = (x1+s) * witness(x1)  -- computed on-chain once x1 is known
 * `s` is only ever used locally in the test (standing in for the operator's
 * secret) to compute the (x1+s) scalar — it is never passed to the contract.
 */
contract RootChainUTXONguyenExitTest is Test {
    RootChainUTXONguyen public rootChain;
    PlasmaToken public token;

    address public operator = address(0x1);
    address public user1 = address(0x2);

    uint256 constant S = 99999;
    uint256 constant X2 = 54321;

    // witness(x1) = (X2+S)*G1 -- fixed, independent of the dynamic utxoId
    NguyenAccumulator.G1Point W1_FIXED = NguyenAccumulator.G1Point(
        15686555898551227133602083906422253383944961120766672383191982524650970147166,
        9564972299175120124425431391350959216522398166592757150442028172293570310390
    );

    // srsG2S = S*G2
    NguyenAccumulator.G2Point SRS_G2_S = NguyenAccumulator.G2Point(
        19944062196999292217340324684523328346976549701272278208037319921883663435799,
        3289570529976017624722293624083213126198260445020874259964014226701140267896,
        15877087189684248937435434723209703660656215357918464329240375840830271805772,
        18006498401679630983400710337483510829996648251608781136986721441334541668416
    );

    function setUp() public {
        rootChain = new RootChainUTXONguyen(operator, SRS_G2_S);
        token = new PlasmaToken("Test Token", "TEST", 1_000_000 * 10 ** 18);
        token.transfer(user1, 1000 * 10 ** 18);
    }

    function _deposit(address user, uint256 amount) internal returns (bytes32 utxoId) {
        vm.startPrank(user);
        token.approve(address(rootChain), amount);
        utxoId = rootChain.deposit(address(token), amount);
        vm.stopPrank();
    }

    /// @dev accumulatorValue = (x1+S) * W1_FIXED, exactly reproducing
    /// E*G1 = (x1+S)*(X2+S)*G1 for the 2-element set {x1, X2}.
    function _accumulatorFor(bytes32 utxoId) internal view returns (NguyenAccumulator.G1Point memory) {
        uint256 x1 = uint256(utxoId);
        return NguyenAccumulator.g1ScalarMul(W1_FIXED, x1 + S);
    }

    function testStartExit_SucceedsWithValidWitness() public {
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

    /// @dev Core soundness assertion for Jalur B: a witness that is valid for
    /// a DIFFERENT (real, committed) UTXO must not verify for this one — the
    /// pairing check binds witness to element, unlike the additive ECC
    /// accumulator where witness' = A - e'*G works for any element.
    function testStartExit_RevertsOnMismatchedWitness() public {
        bytes32 realUtxo = _deposit(user1, 100 * 10 ** 18);
        bytes32 otherUtxo = _deposit(user1, 50 * 10 ** 18);
        NguyenAccumulator.G1Point memory accVal = _accumulatorFor(realUtxo);

        vm.prank(operator);
        rootChain.submitBlock(accVal, 1);
        uint256 blockNumber = rootChain.currentPlasmaBlock();

        // W1_FIXED is only valid as a witness for `realUtxo`, not `otherUtxo`.
        vm.prank(user1);
        vm.expectRevert("Invalid membership proof");
        rootChain.startExit(otherUtxo, blockNumber, W1_FIXED);
    }

    /// @dev The classic ECC-style forgery attempt — reusing the accumulator
    /// value itself as a "witness" — must fail against the pairing check.
    function testStartExit_RevertsOnNaiveForgeryUsingAccumulatorAsWitness() public {
        bytes32 utxoId = _deposit(user1, 100 * 10 ** 18);
        NguyenAccumulator.G1Point memory accVal = _accumulatorFor(utxoId);

        vm.prank(operator);
        rootChain.submitBlock(accVal, 1);
        uint256 blockNumber = rootChain.currentPlasmaBlock();

        vm.prank(user1);
        vm.expectRevert("Invalid membership proof");
        rootChain.startExit(utxoId, blockNumber, accVal);
    }

    function testChallengeExitWithSpendProof_SucceedsWithValidWitness() public {
        bytes32 utxoId = _deposit(user1, 100 * 10 ** 18);
        NguyenAccumulator.G1Point memory depositAcc = _accumulatorFor(utxoId);

        vm.prank(operator);
        rootChain.submitBlock(depositAcc, 1);
        uint256 depositBlock = rootChain.currentPlasmaBlock();

        vm.prank(user1);
        rootChain.startExit(utxoId, depositBlock, W1_FIXED);

        bytes32 exitId = keccak256(abi.encodePacked(user1, utxoId, depositBlock, block.timestamp));

        bytes32 spendingTxHash = keccak256(abi.encodePacked("spend", utxoId));
        NguyenAccumulator.G1Point memory spendAcc = _accumulatorFor(spendingTxHash);

        vm.prank(operator);
        rootChain.submitBlock(spendAcc, 1);
        uint256 spendBlock = rootChain.currentPlasmaBlock();

        rootChain.challengeExitWithSpendProof(exitId, spendingTxHash, spendBlock, W1_FIXED);

        RootChainUTXONguyen.Exit memory exit = rootChain.getExit(exitId);
        assertTrue(exit.challenged, "exit should be challenged");
        assertTrue(exit.processed, "exit should be processed");
    }

    /// @dev A transfer output has no L1 record until the operator registers
    /// it — without this, the recipient could never startExit funds they
    /// received via an L2 transfer (deposit() is the only other way an L1
    /// UTXO record gets created).
    function testRegisterTransferUtxo_AllowsSubsequentExit() public {
        bytes32 transferOutputId = keccak256("l2-transfer-output");

        vm.prank(operator);
        rootChain.registerTransferUtxo(transferOutputId, user1, address(token), 42 * 10 ** 18);

        RootChainUTXONguyen.UTXO memory utxo = rootChain.getUtxo(transferOutputId);
        assertEq(utxo.owner, user1);
        assertEq(utxo.amount, 42 * 10 ** 18);
        assertFalse(utxo.spent);

        NguyenAccumulator.G1Point memory accVal = _accumulatorFor(transferOutputId);
        vm.prank(operator);
        rootChain.submitBlock(accVal, 1);
        uint256 blockNumber = rootChain.currentPlasmaBlock();

        vm.prank(user1);
        rootChain.startExit(transferOutputId, blockNumber, W1_FIXED);

        (bool canExit, ) = rootChain.canExit(transferOutputId);
        assertFalse(canExit, "registered transfer UTXO should now have a pending exit");
    }

    function testRegisterTransferUtxo_RevertsIfAlreadyRegistered() public {
        bytes32 utxoId = _deposit(user1, 100 * 10 ** 18);

        vm.prank(operator);
        vm.expectRevert("UTXO already registered");
        rootChain.registerTransferUtxo(utxoId, user1, address(token), 1 * 10 ** 18);
    }
}
