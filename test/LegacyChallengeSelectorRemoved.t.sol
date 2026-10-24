// SPDX-License-Identifier: MIT
pragma solidity ^0.8.30;

import "forge-std/Test.sol";
import "../src/RootChainUTXO.sol";
import "../src/RootChainUTXONguyen.sol";
import "../src/libraries/ECCAccumulator.sol";
import "../src/libraries/NguyenAccumulator.sol";

/**
 * @title LegacyChallengeSelectorRemovedTest
 * @dev TUGAS_REPO_LANJUTAN.md Tugas 1, step 5 — proves the unauthenticated
 * `challengeExitWithSpendProof` selector is no longer callable on either
 * production contract. Both contracts have no fallback/receive function, so
 * an unrecognized selector reverts with no data at the EVM level.
 */
contract LegacyChallengeSelectorRemovedTest is Test {
    function testMerkle_OldChallengeSelectorRevertsOnProduction() public {
        RootChainUTXO rootChain = new RootChainUTXO(address(0x1), false);

        bytes32[] memory emptyProof = new bytes32[](0);
        bytes memory data = abi.encodeWithSignature(
            "challengeExitWithSpendProof(bytes32,bytes32,uint256,(uint256,uint256),bytes32[])",
            bytes32(0),
            bytes32(0),
            uint256(0),
            ECCAccumulator.Point(0, 0),
            emptyProof
        );

        (bool success, ) = address(rootChain).call(data);
        assertFalse(success, "old unauthenticated challenge selector must not exist on production Merkle gate");
    }

    function testNguyen_OldChallengeSelectorRevertsOnProduction() public {
        NguyenAccumulator.G2Point memory srs = NguyenAccumulator.G2Point(1, 2, 3, 4);
        RootChainUTXONguyen rootChain = new RootChainUTXONguyen(address(0x1), srs, false);

        bytes memory data = abi.encodeWithSignature(
            "challengeExitWithSpendProof(bytes32,bytes32,uint256,(uint256,uint256))",
            bytes32(0),
            bytes32(0),
            uint256(0),
            NguyenAccumulator.G1Point(0, 0)
        );

        (bool success, ) = address(rootChain).call(data);
        assertFalse(success, "old unauthenticated challenge selector must not exist on production Nguyen gate");
    }
}
