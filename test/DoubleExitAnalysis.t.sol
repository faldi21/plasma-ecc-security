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
 * @title DoubleExitMerkleTest
 * @dev TUGAS_REPO_LANJUTAN.md Tugas 2 — does the Merkle gate (RootChainUTXO)
 * let a user exit a deposit UTXO that they already spent on L2, because the
 * gate never synchronizes L2 spend status to L1 per transfer (no
 * syncUtxoSpent call, no watcher — see TUGAS_REPO_P7_T1_JAWABAN.md A1.2)?
 *
 * Scenario (exactly as specified):
 *   1. deposit d on L1 (utxo.owner = user)
 *   2. user spends d on L2 (simulated: operator commits a later block whose
 *      Merkle tree includes spentLeaf(d), exactly mirroring what a real
 *      backend watching L2 would eventually publish — but, crucially,
 *      nobody calls any challenge function against d's exit)
 *   3. user calls startExit(d) against the ORIGINAL deposit block — L1 has
 *      no synchronous record that d was spent
 *   4. nobody challenges before the exit period elapses; finalizeExit
 *      withdraws the already-spent funds
 */
contract DoubleExitMerkleTest is Test {
    RootChainUTXO public rootChain;
    PlasmaToken public token;

    address public operator = address(0x1);
    address public user1 = address(0x2);

    ECCAccumulator.Point internal G =
        ECCAccumulator.Point(
            0x79BE667EF9DCBBAC55A06295CE870B07029BFCDB2DCE28D959F2815B16F81798,
            0x483ADA7726A3C4655DA4FBFC0E1108A8FD17B448A68554199C47D08FFB10D4B8
        );

    function setUp() public {
        rootChain = new RootChainUTXO(operator, false);
        token = new PlasmaToken("Test Token", "TEST", 1_000_000 * 10 ** 18);
        token.transfer(user1, 1000 * 10 ** 18);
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

    /// @dev Step 1: deposit. Step 3-4 happen inline; step 2 (L2 spend) is
    /// simulated by committing a later block whose Merkle tree genuinely
    /// includes spentLeaf(d) — exactly what a real backend would eventually
    /// publish for a spend — but with NO challenge ever submitted against it.
    function testDoubleExit_SpentDepositStillFinalizes() public {
        // 1. Deposit d on L1.
        bytes32 d = _deposit(user1, 100 * 10 ** 18);
        bytes32 otherLeaf = keccak256("unrelated-tx");
        (bytes32 depositRoot, bytes32[] memory depositProof) = _twoLeafTree(d, otherLeaf);
        (ECCAccumulator.Point memory accVal, ECCAccumulator.Point memory witness) = _honestAccumulatorAndWitness(d);

        vm.prank(operator);
        rootChain.submitBlock(accVal, depositRoot, 1);
        uint256 depositBlock = rootChain.currentPlasmaBlock();

        // 2. User spends d on L2. Nobody on L1 is told synchronously — the
        // Merkle gate has no syncUtxoSpent call and no watcher at all (see
        // TUGAS_REPO_P7_T1_JAWABAN.md A1.2). We still publish the spend tag
        // in a later block, exactly as a real backend eventually would when
        // building the next block's Merkle tree, to show that publishing
        // alone is not enough without someone actually challenging.
        bytes32 spentLeaf = keccak256(abi.encodePacked(d, "SPENT"));
        bytes32 spendFiller = keccak256("filler-spend");
        (bytes32 spendRoot, ) = _twoLeafTree(spentLeaf, spendFiller);
        (ECCAccumulator.Point memory spendAccVal, ) = _honestAccumulatorAndWitness(spentLeaf);
        vm.prank(operator);
        rootChain.submitBlock(spendAccVal, spendRoot, 1);

        // 3. User calls startExit(d) against the ORIGINAL deposit block.
        // utxo.spent is still false — nothing in this gate ever sets it for
        // an L2-only spend — so this succeeds.
        vm.prank(user1);
        rootChain.startExit(d, depositBlock, witness, depositProof);
        bytes32 exitId = keccak256(abi.encodePacked(user1, d, depositBlock, block.timestamp));

        // 4. Nobody challenges (challengeExitWithSignedSpend exists and
        // WOULD reject an unsigned/unrelated spend, and COULD succeed here
        // if someone with the signed L2 spend tx bothered to call it — but
        // nothing in this gate's backend/watcher does so automatically; see
        // TUGAS_REPO_P7_T1_JAWABAN.md B4 "Padanan di gate Merkle: tidak ada
        // yang bisa diubah"). Exit period elapses, finalizeExit succeeds.
        vm.warp(block.timestamp + rootChain.EXIT_PERIOD() + 1);
        uint256 balanceBefore = token.balanceOf(user1);

        vm.prank(user1);
        rootChain.finalizeExit(exitId);

        assertEq(token.balanceOf(user1), balanceBefore + 100 * 10 ** 18, "double-exit succeeded: already-spent funds withdrawn");
        RootChainUTXO.Exit memory exit = rootChain.getExit(exitId);
        assertTrue(exit.processed);
        assertFalse(exit.challenged);
    }
}

/**
 * @title DoubleExitNguyenTest
 * @dev Same scenario as above, run against the Nguyen gate under all three
 * conditions TUGAS_REPO_LANJUTAN.md Tugas 2 asks for: preventive sync,
 * reactive without a watcher, and reactive with a watcher.
 */
contract DoubleExitNguyenTest is Test {
    RootChainUTXONguyen public rootChain;
    PlasmaToken public token;

    address public operator = address(0x1);
    uint256 constant USER1_PK = 0xA11CE;
    address public user1;
    address public user2 = address(0x4);

    uint256 constant S = 99999;
    uint256 constant X2 = 54321;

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

    /// @dev TUGAS_REPO_LANJUTAN_2.md Tugas 1 added `reactiveMode` as an
    /// immutable constructor param — each test below now deploys explicitly
    /// with the mode it actually exercises, instead of sharing one instance
    /// from setUp(), since the three conditions here need different modes.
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

    /// @dev Condition 1 — preventive mode: backend calls syncUtxoSpent on
    /// the input BEFORE the transfer is considered final (see
    /// PlasmaServiceUTXONguyen.ts preventive branch). startExit must now see
    /// utxo.spent == true and reject the double-exit attempt outright.
    function testPreventive_SyncedSpend_RevertsAtStartExit() public {
        rootChain = _deploy(false);
        bytes32 d = _deposit(user1, 100 * 10 ** 18);
        NguyenAccumulator.G1Point memory depositAcc = _accumulatorFor(d);
        vm.prank(operator);
        rootChain.submitBlock(depositAcc, 1);
        uint256 depositBlock = rootChain.currentPlasmaBlock();

        // 2. User spends d on L2; preventive-mode backend syncs it to L1
        // synchronously, BEFORE the user could race a startExit call in.
        vm.prank(operator);
        rootChain.syncUtxoSpent(d, keccak256(abi.encodePacked("spend", d)));

        // 3. startExit now rejects outright — no need to even reach a
        // challenge, this is the whole point of preventive sync.
        vm.prank(user1);
        vm.expectRevert("UTXO already spent on L2");
        rootChain.startExit(d, depositBlock, W1_FIXED);
    }

    /// @dev Condition 2 — reactive mode, no watcher running at all: the
    /// spend tag is committed to the accumulator (as reactive mode does)
    /// but nothing ever calls challengeExitWithSignedSpend. Same outcome as
    /// the Merkle gate: the double-exit succeeds.
    function testReactiveWithoutWatcher_DoubleExit_Finalizes() public {
        rootChain = _deploy(true);
        bytes32 d = _deposit(user1, 100 * 10 ** 18);
        NguyenAccumulator.G1Point memory depositAcc = _accumulatorFor(d);
        vm.prank(operator);
        rootChain.submitBlock(depositAcc, 1);
        uint256 depositBlock = rootChain.currentPlasmaBlock();

        // 2. Reactive mode: spentTag(d) is committed to the accumulator via
        // the normal block-submission path (no synchronous L1 call) — this
        // mirrors PlasmaServiceUTXONguyen.ts's reactive branch exactly.
        NguyenAccumulator.G1Point memory spendAcc = _accumulatorFor(_spentTag(d));
        vm.prank(operator);
        rootChain.submitBlock(spendAcc, 1);

        // 3. utxo.spent is still false — startExit succeeds.
        vm.prank(user1);
        rootChain.startExit(d, depositBlock, W1_FIXED);
        bytes32 exitId = keccak256(abi.encodePacked(user1, d, depositBlock, block.timestamp));

        // 4. No watcher runs (simulated by simply never calling
        // challengeExitWithSignedSpend). Exit period elapses, finalize
        // succeeds — the double-exit is NOT caught without an active
        // watcher, exactly as the reactive design assumes one is running.
        vm.warp(block.timestamp + rootChain.EXIT_PERIOD() + 1);
        uint256 balanceBefore = token.balanceOf(user1);
        vm.prank(user1);
        rootChain.finalizeExit(exitId);

        assertEq(token.balanceOf(user1), balanceBefore + 100 * 10 ** 18, "double-exit succeeded without a watcher");
    }

    /// @dev Condition 3 — reactive mode WITH a watcher that reacts to the
    /// committed spend tag by calling challengeExitWithSignedSpend using the
    /// real signed L2 spend transaction. This is the live production
    /// defense (see PlasmaServiceUTXONguyen.ts checkPendingChallenges,
    /// already validated end-to-end on Sepolia per prior session notes).
    function testReactiveWithWatcher_DoubleExit_RevertsAtFinalize() public {
        rootChain = _deploy(true);
        bytes32 d = _deposit(user1, 100 * 10 ** 18);
        NguyenAccumulator.G1Point memory depositAcc = _accumulatorFor(d);
        vm.prank(operator);
        rootChain.submitBlock(depositAcc, 1);
        uint256 depositBlock = rootChain.currentPlasmaBlock();

        vm.prank(user1);
        rootChain.startExit(d, depositBlock, W1_FIXED);
        bytes32 exitId = keccak256(abi.encodePacked(user1, d, depositBlock, block.timestamp));

        // 2. The real signed L2 spend of d (user1 -> user2), captured by the
        // backend's signedSpendByUtxoId map (see
        // TUGAS_REPO_P7_T1_JAWABAN.md B4) for the watcher to replay.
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

        // Watcher reacts: calls challengeExitWithSignedSpend before the
        // exit period elapses.
        rootChain.challengeExitWithSignedSpend(exitId, inputs, outputs, amounts, 0, signature, spendBlock, W1_FIXED);

        vm.warp(block.timestamp + rootChain.EXIT_PERIOD() + 1);
        vm.prank(user1);
        vm.expectRevert("Exit already processed");
        rootChain.finalizeExit(exitId);
    }
}
