// SPDX-License-Identifier: MIT
pragma solidity ^0.8.30;

import "forge-std/Test.sol";
import "../src/RootChainUTXO.sol";
import "../src/RootChainUTXONguyen.sol";
import "../src/PlasmaToken.sol";
import "../src/libraries/ECCAccumulator.sol";
import "../src/libraries/NguyenAccumulator.sol";
import {MessageHashUtils} from "@openzeppelin/contracts/utils/cryptography/MessageHashUtils.sol";

/**
 * @title ReactiveModeMerkleTest
 * @dev TUGAS_REPO_LANJUTAN_2.md Tugas 1 — proves the registry-trust exit
 * cancellation path (syncUtxoSpent/batchSyncUtxoSpent/challengeExitSimple)
 * is fully closed on the Merkle gate (RootChainUTXO.sol) once deployed with
 * `reactiveMode = true`, and that this closes the "malicious operator
 * fabricates utxo.spent and cancels an honest exit" attack from the task
 * description without weakening normal exit/finalize flow. Also proves
 * preventive-mode (reactiveMode = false) behavior is unchanged.
 */
contract ReactiveModeMerkleTest is Test {
    RootChainUTXO public rootChain;
    PlasmaToken public token;

    address public operator = address(0x1);
    uint256 constant USER1_PK = 0xB0B;
    address public user1;
    address public user2 = address(0x5);

    ECCAccumulator.Point internal G =
        ECCAccumulator.Point(
            0x79BE667EF9DCBBAC55A06295CE870B07029BFCDB2DCE28D959F2815B16F81798,
            0x483ADA7726A3C4655DA4FBFC0E1108A8FD17B448A68554199C47D08FFB10D4B8
        );

    function setUp() public {
        user1 = vm.addr(USER1_PK);
        token = new PlasmaToken("Test Token", "TEST", 1_000_000 * 10 ** 18);
        token.transfer(user1, 1000 * 10 ** 18);
    }

    function _deploy(bool reactive) internal returns (RootChainUTXO) {
        return new RootChainUTXO(operator, reactive);
    }

    function _hashPair(bytes32 a, bytes32 b) internal pure returns (bytes32) {
        return a < b ? keccak256(abi.encodePacked(a, b)) : keccak256(abi.encodePacked(b, a));
    }

    function _twoLeafTree(bytes32 leafA, bytes32 leafB)
        internal
        pure
        returns (bytes32 root, bytes32[] memory proofForA)
    {
        root = _hashPair(leafA, leafB);
        proofForA = new bytes32[](1);
        proofForA[0] = leafB;
    }

    function _honestAccumulatorAndWitness(bytes32 element)
        internal
        view
        returns (ECCAccumulator.Point memory accumulatorValue, ECCAccumulator.Point memory witness)
    {
        ECCAccumulator.Point memory eG = ECCAccumulator.scalarMul(G, uint256(element));
        accumulatorValue = ECCAccumulator.pointAdd(G, eG);
        witness = G;
    }

    function _deposit(address user, uint256 amount) internal returns (bytes32 utxoId) {
        vm.startPrank(user);
        token.approve(address(rootChain), amount);
        utxoId = rootChain.deposit(address(token), amount);
        vm.stopPrank();
    }

    /// @dev Deposit + submitBlock + startExit for user1, returning the exit
    /// id and the deposit block number (needed by some tests to build a
    /// later spend block).
    function _depositAndStartExit(uint256 amount)
        internal
        returns (bytes32 utxoId, bytes32 exitId, uint256 depositBlock)
    {
        utxoId = _deposit(user1, amount);
        bytes32 otherLeaf = keccak256("unrelated-tx");
        (bytes32 depositRoot, bytes32[] memory depositProof) = _twoLeafTree(utxoId, otherLeaf);
        (ECCAccumulator.Point memory accVal, ECCAccumulator.Point memory witness) =
            _honestAccumulatorAndWitness(utxoId);

        vm.prank(operator);
        rootChain.submitBlock(accVal, depositRoot, 1);
        depositBlock = rootChain.currentPlasmaBlock();

        vm.prank(user1);
        rootChain.startExit(utxoId, depositBlock, witness, depositProof);
        exitId = keccak256(abi.encodePacked(user1, utxoId, depositBlock, block.timestamp));
    }

    /// @dev Item 1 — reactive: syncUtxoSpent from the operator reverts.
    function testReactive_SyncUtxoSpent_Reverts() public {
        rootChain = _deploy(true);
        bytes32 d = _deposit(user1, 100 * 10 ** 18);

        vm.prank(operator);
        vm.expectRevert("Disabled in reactive mode");
        rootChain.syncUtxoSpent(d, keccak256("fake-spend"));
    }

    /// @dev Item 1b — reactive: batchSyncUtxoSpent from the operator reverts.
    function testReactive_BatchSyncUtxoSpent_Reverts() public {
        rootChain = _deploy(true);
        bytes32 d = _deposit(user1, 100 * 10 ** 18);

        bytes32[] memory ids = new bytes32[](1);
        ids[0] = d;
        bytes32[] memory hashes = new bytes32[](1);
        hashes[0] = keccak256("fake-spend");

        vm.prank(operator);
        vm.expectRevert("Disabled in reactive mode");
        rootChain.batchSyncUtxoSpent(ids, hashes);
    }

    /// @dev Item 2 — reactive: challengeExitSimple reverts (even though
    /// nothing could have set utxo.spent = true via the registry anyway,
    /// this proves the selector itself is closed, not merely unreachable).
    function testReactive_ChallengeExitSimple_Reverts() public {
        rootChain = _deploy(true);
        (, bytes32 exitId,) = _depositAndStartExit(100 * 10 ** 18);

        vm.expectRevert("Disabled in reactive mode");
        rootChain.challengeExitSimple(exitId);
    }

    /// @dev Item 3 — reactive: malicious-operator scenario. Operator tries
    /// every registry-trust path available to flag an honest, never-spent
    /// deposit as spent and cancel its exit; all revert, and the honest
    /// exit finalizes normally after the exit period.
    function testReactive_MaliciousOperator_CannotCancelHonestExit() public {
        rootChain = _deploy(true);
        (bytes32 d, bytes32 exitId,) = _depositAndStartExit(100 * 10 ** 18);

        vm.prank(operator);
        vm.expectRevert("Disabled in reactive mode");
        rootChain.syncUtxoSpent(d, keccak256("operator-lie"));

        vm.expectRevert("Disabled in reactive mode");
        rootChain.challengeExitSimple(exitId);

        vm.warp(block.timestamp + rootChain.EXIT_PERIOD() + 1);
        uint256 balanceBefore = token.balanceOf(user1);

        vm.prank(user1);
        rootChain.finalizeExit(exitId);

        assertEq(token.balanceOf(user1), balanceBefore + 100 * 10 ** 18, "honest exit must finalize");
        RootChainUTXO.Exit memory exit = rootChain.getExit(exitId);
        assertTrue(exit.processed);
        assertFalse(exit.challenged);
    }

    /// @dev Item 4 — reactive: a genuine double-exit is still rejected via
    /// challengeExitWithSignedSpend (the one surviving defense once the
    /// registry path is closed) — regression of DoubleExitAnalysis's
    /// watcher-present scenario, now with reactiveMode explicitly true.
    function testReactive_DoubleExit_StillRejectedViaSignedSpendChallenge() public {
        rootChain = _deploy(true);
        (bytes32 d, bytes32 exitId, uint256 depositBlock) = _depositAndStartExit(100 * 10 ** 18);

        bytes32[] memory inputs = new bytes32[](1);
        inputs[0] = d;
        address[] memory outputs = new address[](1);
        outputs[0] = user2;
        uint256[] memory amounts = new uint256[](1);
        amounts[0] = 100 * 10 ** 18;
        bytes32 txHash = keccak256(abi.encodePacked(inputs, outputs, amounts, uint256(0)));
        bytes32 digest = MessageHashUtils.toEthSignedMessageHash(txHash);
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(USER1_PK, digest);
        bytes memory signature = abi.encodePacked(r, s, v);

        bytes32 spentLeaf = keccak256(abi.encodePacked(d, "SPENT"));
        bytes32 spendFiller = keccak256("filler-spend");
        (bytes32 spendRoot, bytes32[] memory spendProof) = _twoLeafTree(spentLeaf, spendFiller);
        (ECCAccumulator.Point memory spendAccVal,) = _honestAccumulatorAndWitness(spentLeaf);
        vm.prank(operator);
        rootChain.submitBlock(spendAccVal, spendRoot, 1);
        uint256 spendBlock = rootChain.currentPlasmaBlock();
        require(spendBlock > depositBlock, "sanity: spend after deposit block");

        rootChain.challengeExitWithSignedSpend(exitId, inputs, outputs, amounts, 0, signature, spendBlock, spendProof);

        vm.warp(block.timestamp + rootChain.EXIT_PERIOD() + 1);
        vm.prank(user1);
        vm.expectRevert("Exit already processed");
        rootChain.finalizeExit(exitId);
    }

    /// @dev Item 5 — preventive: old behavior unchanged. syncUtxoSpent and
    /// challengeExitSimple both still work exactly as before this task.
    function testPreventive_OldBehaviorUnchanged() public {
        rootChain = _deploy(false);
        (bytes32 d, bytes32 exitId,) = _depositAndStartExit(100 * 10 ** 18);

        vm.prank(operator);
        rootChain.syncUtxoSpent(d, keccak256("genuine-spend"));

        rootChain.challengeExitSimple(exitId);

        RootChainUTXO.Exit memory exit = rootChain.getExit(exitId);
        assertTrue(exit.challenged, "preventive mode: challengeExitSimple must still work");
        assertTrue(exit.processed);
    }
}

/**
 * @title ReactiveModeNguyenTest
 * @dev Same five scenarios as ReactiveModeMerkleTest, against the Nguyen
 * gate (RootChainUTXONguyen.sol). Fixture constants (W1_FIXED, SRS_G2_S, S)
 * match DoubleExitAnalysis.t.sol's DoubleExitNguyenTest exactly — same
 * two-element-accumulator trick, see that file's docstring for the identity.
 */
contract ReactiveModeNguyenTest is Test {
    RootChainUTXONguyen public rootChain;
    PlasmaToken public token;

    address public operator = address(0x1);
    uint256 constant USER1_PK = 0xA11CE;
    address public user1;
    address public user2 = address(0x4);

    uint256 constant S = 99999;

    NguyenAccumulator.G1Point W1_FIXED = NguyenAccumulator.G1Point(
        15686555898551227133602083906422253383944961120766672383191982524650970147166,
        9564972299175120124425431391350959216522398166592757150442028172293570310390
    );

    NguyenAccumulator.G2Point SRS_G2_S = NguyenAccumulator.G2Point(
        19944062196999292217340324684523328346976549701272278208037319921883663435799,
        3289570529976017624722293624083213126198260445020874259964014226701140267896,
        15877087189684248937435434723209703660656215357918464329240375840830271805772,
        18006498401679630983400710337483510829996648251608781136986721441334541668416
    );

    function setUp() public {
        user1 = vm.addr(USER1_PK);
        token = new PlasmaToken("Test Token", "TEST", 1_000_000 * 10 ** 18);
        token.transfer(user1, 1000 * 10 ** 18);
    }

    function _deploy(bool reactive) internal returns (RootChainUTXONguyen) {
        return new RootChainUTXONguyen(operator, SRS_G2_S, reactive);
    }

    function _deposit(address user, uint256 amount) internal returns (bytes32 utxoId) {
        vm.startPrank(user);
        token.approve(address(rootChain), amount);
        utxoId = rootChain.deposit(address(token), amount);
        vm.stopPrank();
    }

    function _accumulatorFor(bytes32 element) internal view returns (NguyenAccumulator.G1Point memory) {
        return NguyenAccumulator.g1ScalarMul(W1_FIXED, uint256(element) + S);
    }

    function _spentTag(bytes32 utxoId) internal pure returns (bytes32) {
        return keccak256(abi.encodePacked(utxoId, "SPENT"));
    }

    function _depositAndStartExit(uint256 amount)
        internal
        returns (bytes32 utxoId, bytes32 exitId, uint256 depositBlock)
    {
        utxoId = _deposit(user1, amount);
        NguyenAccumulator.G1Point memory depositAcc = _accumulatorFor(utxoId);
        vm.prank(operator);
        rootChain.submitBlock(depositAcc, 1);
        depositBlock = rootChain.currentPlasmaBlock();

        vm.prank(user1);
        rootChain.startExit(utxoId, depositBlock, W1_FIXED);
        exitId = keccak256(abi.encodePacked(user1, utxoId, depositBlock, block.timestamp));
    }

    /// @dev Item 1 — reactive: syncUtxoSpent from the operator reverts.
    function testReactive_SyncUtxoSpent_Reverts() public {
        rootChain = _deploy(true);
        bytes32 d = _deposit(user1, 100 * 10 ** 18);

        vm.prank(operator);
        vm.expectRevert("Disabled in reactive mode");
        rootChain.syncUtxoSpent(d, keccak256("fake-spend"));
    }

    /// @dev Item 2 — reactive: challengeExitSimple reverts.
    function testReactive_ChallengeExitSimple_Reverts() public {
        rootChain = _deploy(true);
        (, bytes32 exitId,) = _depositAndStartExit(100 * 10 ** 18);

        vm.expectRevert("Disabled in reactive mode");
        rootChain.challengeExitSimple(exitId);
    }

    /// @dev Item 3 — reactive: malicious-operator scenario, mirroring the
    /// Merkle-gate test above.
    function testReactive_MaliciousOperator_CannotCancelHonestExit() public {
        rootChain = _deploy(true);
        (bytes32 d, bytes32 exitId,) = _depositAndStartExit(100 * 10 ** 18);

        vm.prank(operator);
        vm.expectRevert("Disabled in reactive mode");
        rootChain.syncUtxoSpent(d, keccak256("operator-lie"));

        vm.expectRevert("Disabled in reactive mode");
        rootChain.challengeExitSimple(exitId);

        vm.warp(block.timestamp + rootChain.EXIT_PERIOD() + 1);
        uint256 balanceBefore = token.balanceOf(user1);

        vm.prank(user1);
        rootChain.finalizeExit(exitId);

        assertEq(token.balanceOf(user1), balanceBefore + 100 * 10 ** 18, "honest exit must finalize");
        RootChainUTXONguyen.Exit memory exit = rootChain.getExit(exitId);
        assertTrue(exit.processed);
        assertFalse(exit.challenged);
    }

    /// @dev Item 4 — reactive: double-exit with a watcher present is still
    /// rejected via challengeExitWithSignedSpend — same as
    /// DoubleExitAnalysis's testReactiveWithWatcher_DoubleExit_RevertsAtFinalize,
    /// kept here too so all 5 items live together per gate.
    function testReactive_DoubleExit_StillRejectedViaSignedSpendChallenge() public {
        rootChain = _deploy(true);
        (bytes32 d, bytes32 exitId,) = _depositAndStartExit(100 * 10 ** 18);

        bytes32[] memory inputs = new bytes32[](1);
        inputs[0] = d;
        address[] memory outputs = new address[](1);
        outputs[0] = user2;
        uint256[] memory amounts = new uint256[](1);
        amounts[0] = 100 * 10 ** 18;
        bytes32 txHash = keccak256(abi.encodePacked(inputs, outputs, amounts, uint256(0)));
        bytes32 digest = MessageHashUtils.toEthSignedMessageHash(txHash);
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(USER1_PK, digest);
        bytes memory signature = abi.encodePacked(r, s, v);

        NguyenAccumulator.G1Point memory spendAcc = _accumulatorFor(_spentTag(d));
        vm.prank(operator);
        rootChain.submitBlock(spendAcc, 1);
        uint256 spendBlock = rootChain.currentPlasmaBlock();

        rootChain.challengeExitWithSignedSpend(exitId, inputs, outputs, amounts, 0, signature, spendBlock, W1_FIXED);

        vm.warp(block.timestamp + rootChain.EXIT_PERIOD() + 1);
        vm.prank(user1);
        vm.expectRevert("Exit already processed");
        rootChain.finalizeExit(exitId);
    }

    /// @dev Item 5 — preventive: old behavior unchanged.
    function testPreventive_OldBehaviorUnchanged() public {
        rootChain = _deploy(false);
        (bytes32 d, bytes32 exitId,) = _depositAndStartExit(100 * 10 ** 18);

        vm.prank(operator);
        rootChain.syncUtxoSpent(d, keccak256("genuine-spend"));

        rootChain.challengeExitSimple(exitId);

        RootChainUTXONguyen.Exit memory exit = rootChain.getExit(exitId);
        assertTrue(exit.challenged, "preventive mode: challengeExitSimple must still work");
        assertTrue(exit.processed);
    }
}
