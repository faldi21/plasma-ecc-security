// SPDX-License-Identifier: MIT
pragma solidity ^0.8.30;

import "forge-std/Test.sol";
import "../src/RootChainUTXONguyen.sol";
import "../src/RootChainUTXO.sol";
import "../src/PlasmaToken.sol";
import "../src/libraries/NguyenAccumulator.sol";
import "../src/libraries/ECCAccumulator.sol";

/**
 * @title PreventiveModeGasBenchmark
 * @dev Measures the actual L1 gas cost of the calls PlasmaServiceUTXONguyen
 * makes per L2 transfer when NGUYEN_EXIT_MODE=preventive (syncUtxoSpent per
 * input, registerTransferUtxo per output — see
 * PlasmaServiceUTXONguyen.ts:451-485). Added for TUGAS_REPO_P7_T1.md
 * Bagian A2.2: no existing test exercised these two calls in a 1-in-2-out or
 * 2-in-2-out shape, so gas for g_p was previously unmeasured. Measurement
 * only — does not modify any contract under test.
 */
contract PreventiveModeGasBenchmarkNguyenTest is Test {
    RootChainUTXONguyen public rootChain;
    PlasmaToken public token;

    address public operator = address(0x1);
    address public user1 = address(0x2);
    address public user2 = address(0x3);

    NguyenAccumulator.G2Point SRS_G2_S = NguyenAccumulator.G2Point(
        19944062196999292217340324684523328346976549701272278208037319921883663435799,
        3289570529976017624722293624083213126198260445020874259964014226701140267896,
        15877087189684248937435434723209703660656215357918464329240375840830271805772,
        18006498401679630983400710337483510829996648251608781136986721441334541668416
    );

    function setUp() public {
        rootChain = new RootChainUTXONguyen(operator, SRS_G2_S, false);
        token = new PlasmaToken("Test Token", "TEST", 1_000_000 * 10 ** 18);
        token.transfer(user1, 1000 * 10 ** 18);
    }

    function _deposit(address user, uint256 amount) internal returns (bytes32 utxoId) {
        vm.startPrank(user);
        token.approve(address(rootChain), amount);
        utxoId = rootChain.deposit(address(token), amount);
        vm.stopPrank();
    }

    /// g_p components, 1-input-2-output transfer: 1x syncUtxoSpent (input),
    /// 2x registerTransferUtxo (outputs). Mirrors
    /// PlasmaServiceUTXONguyen.transferUtxo's preventive branch exactly.
    function testGas_Preventive_1In2Out() public {
        bytes32 input1 = _deposit(user1, 100 ether);

        vm.startPrank(operator);

        uint256 g0 = gasleft();
        rootChain.syncUtxoSpent(input1, keccak256("tx-1in2out"));
        uint256 gasSyncUtxoSpent = g0 - gasleft();

        bytes32 out1 = keccak256(abi.encodePacked("out1-1in2out"));
        bytes32 out2 = keccak256(abi.encodePacked("out2-1in2out"));

        uint256 g1 = gasleft();
        rootChain.registerTransferUtxo(out1, user2, address(token), 60 ether);
        uint256 gasRegisterOut1 = g1 - gasleft();

        uint256 g2 = gasleft();
        rootChain.registerTransferUtxo(out2, user1, address(token), 40 ether);
        uint256 gasRegisterOut2 = g2 - gasleft();

        vm.stopPrank();

        uint256 total = gasSyncUtxoSpent + gasRegisterOut1 + gasRegisterOut2;

        console2.log("=== g_p: preventive mode, 1-input-2-output ===");
        console2.log("syncUtxoSpent (1x, per input):       ", gasSyncUtxoSpent);
        console2.log("registerTransferUtxo (output 1):     ", gasRegisterOut1);
        console2.log("registerTransferUtxo (output 2):     ", gasRegisterOut2);
        console2.log("TOTAL g_p for this transfer:         ", total);
    }

    /// g_p components, 2-input-2-output transfer: 2x syncUtxoSpent (inputs),
    /// 2x registerTransferUtxo (outputs).
    function testGas_Preventive_2In2Out() public {
        bytes32 input1 = _deposit(user1, 60 ether);
        bytes32 input2 = _deposit(user1, 40 ether);

        vm.startPrank(operator);

        uint256 g0 = gasleft();
        rootChain.syncUtxoSpent(input1, keccak256("tx-2in2out"));
        uint256 gasSyncInput1 = g0 - gasleft();

        uint256 g1 = gasleft();
        rootChain.syncUtxoSpent(input2, keccak256("tx-2in2out"));
        uint256 gasSyncInput2 = g1 - gasleft();

        bytes32 out1 = keccak256(abi.encodePacked("out1-2in2out"));
        bytes32 out2 = keccak256(abi.encodePacked("out2-2in2out"));

        uint256 g2 = gasleft();
        rootChain.registerTransferUtxo(out1, user2, address(token), 60 ether);
        uint256 gasRegisterOut1 = g2 - gasleft();

        uint256 g3 = gasleft();
        rootChain.registerTransferUtxo(out2, user1, address(token), 40 ether);
        uint256 gasRegisterOut2 = g3 - gasleft();

        vm.stopPrank();

        uint256 total = gasSyncInput1 + gasSyncInput2 + gasRegisterOut1 + gasRegisterOut2;

        console2.log("=== g_p: preventive mode, 2-input-2-output ===");
        console2.log("syncUtxoSpent (input 1):              ", gasSyncInput1);
        console2.log("syncUtxoSpent (input 2):              ", gasSyncInput2);
        console2.log("registerTransferUtxo (output 1):      ", gasRegisterOut1);
        console2.log("registerTransferUtxo (output 2):      ", gasRegisterOut2);
        console2.log("TOTAL g_p for this transfer:          ", total);
    }
}

/**
 * @dev Gate Merkle (Jalur A, RootChainUTXO.sol) only has syncUtxoSpent — it
 * has no registerTransferUtxo equivalent (see B0/A1 answer: the Merkle-gate
 * backend, PlasmaServiceUTXO.ts, does not sync L2 transfers to L1
 * synchronously at all; registerExitUtxo is only used at withdrawal
 * aggregation time, a different flow). Measured here only so the
 * syncUtxoSpent cost is comparable across both gates.
 */
contract PreventiveModeGasBenchmarkMerkleTest is Test {
    RootChainUTXO public rootChain;
    PlasmaToken public token;

    address public operator = address(0x1);
    address public user1 = address(0x2);

    function setUp() public {
        rootChain = new RootChainUTXO(operator, false);
        token = new PlasmaToken("Test Token", "TEST", 1_000_000 * 10 ** 18);
        token.transfer(user1, 1000 * 10 ** 18);
    }

    function _deposit(address user, uint256 amount) internal returns (bytes32 utxoId) {
        vm.startPrank(user);
        token.approve(address(rootChain), amount);
        utxoId = rootChain.deposit(address(token), amount);
        vm.stopPrank();
    }

    function testGas_Merkle_SyncUtxoSpent_2Inputs() public {
        bytes32 input1 = _deposit(user1, 60 ether);
        bytes32 input2 = _deposit(user1, 40 ether);

        vm.startPrank(operator);

        uint256 g0 = gasleft();
        rootChain.syncUtxoSpent(input1, keccak256("tx-merkle-2in"));
        uint256 gasSyncInput1 = g0 - gasleft();

        uint256 g1 = gasleft();
        rootChain.syncUtxoSpent(input2, keccak256("tx-merkle-2in"));
        uint256 gasSyncInput2 = g1 - gasleft();

        vm.stopPrank();

        console2.log("=== Merkle gate: syncUtxoSpent (function exists but backend never calls it per-transfer) ===");
        console2.log("syncUtxoSpent (input 1):              ", gasSyncInput1);
        console2.log("syncUtxoSpent (input 2):              ", gasSyncInput2);
        console2.log("NOTE: no registerTransferUtxo on this contract (see B0/A1 answer).");
    }
}
