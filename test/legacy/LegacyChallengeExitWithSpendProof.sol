// SPDX-License-Identifier: MIT
pragma solidity ^0.8.30;

import {MerkleProof} from "@openzeppelin/contracts/utils/cryptography/MerkleProof.sol";
import "../../src/RootChainUTXO.sol";
import "../../src/RootChainUTXONguyen.sol";
import "../../src/libraries/ECCAccumulator.sol";
import "../../src/libraries/NguyenAccumulator.sol";

/**
 * @title LegacyChallengeExitWithSpendProof
 * @dev TUGAS_REPO_LANJUTAN.md Tugas 1 — verbatim copies of the
 * unauthenticated `challengeExitWithSpendProof` function removed from the
 * production contracts (RootChainUTXO.sol, RootChainUTXONguyen.sol). Kept
 * ONLY so `forge test --gas-report` can still measure its gas side-by-side
 * with `challengeExitWithSignedSpend`, for the paper's before/after numbers
 * (see TUGAS_REPO_P7_T1_JAWABAN.md A2.1, B3). NOT deployed anywhere — these
 * contracts exist solely under test/ and are never referenced by
 * backend/abi or any deploy script.
 *
 * Removed because, while callable, this function only verified that SOME
 * spend tag was committed to the accumulator/Merkle tree, trusting the
 * operator to have committed it honestly. A malicious operator could
 * fabricate a spend tag for a UTXO that was never actually spent and cancel
 * any honest exit through it — independent of whether challengeWithSignedSpend
 * also existed, since this function was a second, strictly weaker way to
 * reach the same `exit.challenged = true` state.
 */
contract RootChainUTXOLegacyChallenge is RootChainUTXO {
    constructor(address _operator) RootChainUTXO(_operator, false) {}

    /// @dev Verbatim copy of the function removed from RootChainUTXO.sol —
    /// see git history (pre-Tugas-1) for the original location/docs.
    function challengeExitWithSpendProof(
        bytes32 exitId,
        bytes32 spendingTxHash,
        uint256 spendBlockNumber,
        ECCAccumulator.Point memory spendWitness,
        bytes32[] calldata spendMerkleProof
    ) external {
        spendWitness; // unused — the legacy ECC check was already removed in T1

        Exit storage exit = exits[exitId];

        require(!exit.processed, "Exit already processed");
        require(!exit.challenged, "Exit already challenged");
        require(block.timestamp < exit.exitTime, "Challenge period ended");

        require(spendBlockNumber > exit.blockNumber, "Spend must be after creation");
        require(spendBlockNumber <= currentPlasmaBlock, "Invalid spend block");

        PlasmaBlock storage spendBlock = plasmaBlocks[spendBlockNumber];

        bytes32 spentLeaf = keccak256(abi.encodePacked(exit.utxoId, "SPENT"));

        require(
            MerkleProof.verify(spendMerkleProof, spendBlock.merkleRoot, spentLeaf),
            "Invalid spend Merkle proof"
        );

        exit.challenged = true;
        exit.processed = true;

        utxos[exit.utxoId].spent = true;

        emit ExitChallenged(exitId, msg.sender, spendingTxHash);
    }
}

/**
 * @title RootChainUTXOTrulyUnboundChallenge
 * @dev TUGAS_REPO_R1_MERKLE_GAS.md row 1 — verbatim copy of the Merkle check
 * from `challengeExitWithSpendProof` as it existed BEFORE commit c6e5a62
 * ("bind challengeExitWithSpendProof proof to exit.utxoId"), i.e. the fully
 * unbound form matching the paper's Algorithm 1: the proven leaf is the
 * caller-supplied `spendingTxHash` directly (`e` "supplied by the caller"),
 * not a leaf derived from `exit.utxoId` in trusted storage. The additive ECC
 * accumulator call that this historical function also made is intentionally
 * OMITTED here (that check alone cost 2,141,529 gas per the paper's §4.2/5.4
 * and has already been removed from every contract); this contract isolates
 * the Merkle-only cost of the unbound predicate for the gas comparison in
 * TUGAS_REPO_R1_MERKLE_GAS.md. NOT deployed anywhere — test-only.
 */
contract RootChainUTXOTrulyUnboundChallenge is RootChainUTXO {
    constructor(address _operator) RootChainUTXO(_operator, false) {}

    /// @dev See git show c6e5a62 -- src/RootChainUTXO.sol for the original.
    function challengeExitWithSpendProof(
        bytes32 exitId,
        bytes32 spendingTxHash,
        uint256 spendBlockNumber,
        bytes32[] calldata spendMerkleProof
    ) external {
        Exit storage exit = exits[exitId];

        require(!exit.processed, "Exit already processed");
        require(!exit.challenged, "Exit already challenged");
        require(block.timestamp < exit.exitTime, "Challenge period ended");

        require(spendBlockNumber > exit.blockNumber, "Spend must be after creation");
        require(spendBlockNumber <= currentPlasmaBlock, "Invalid spend block");

        PlasmaBlock storage spendBlock = plasmaBlocks[spendBlockNumber];

        // Fully unbound: `spendingTxHash` is checked as-is, with no
        // derivation from exit.utxoId — the defect the paper formalizes.
        require(
            MerkleProof.verify(spendMerkleProof, spendBlock.merkleRoot, spendingTxHash),
            "Invalid spend Merkle proof"
        );

        exit.challenged = true;
        exit.processed = true;

        utxos[exit.utxoId].spent = true;

        emit ExitChallenged(exitId, msg.sender, spendingTxHash);
    }
}

/// @dev Verbatim copy of the function removed from RootChainUTXONguyen.sol.
contract RootChainUTXONguyenLegacyChallenge is RootChainUTXONguyen {
    constructor(address _operator, NguyenAccumulator.G2Point memory _srsG2S)
        RootChainUTXONguyen(_operator, _srsG2S, false)
    {}

    function challengeExitWithSpendProof(
        bytes32 exitId,
        bytes32 spendingTxHash,
        uint256 spendBlockNumber,
        NguyenAccumulator.G1Point memory spendWitness
    ) external {
        Exit storage exit = exits[exitId];

        require(!exit.processed, "Exit already processed");
        require(!exit.challenged, "Exit already challenged");
        require(block.timestamp < exit.exitTime, "Challenge period ended");

        require(spendBlockNumber > exit.blockNumber, "Spend must be after creation");
        require(spendBlockNumber <= currentPlasmaBlock, "Invalid spend block");

        PlasmaBlock storage spendBlock = plasmaBlocks[spendBlockNumber];

        bytes32 spentTag = keccak256(abi.encodePacked(exit.utxoId, "SPENT"));

        require(
            NguyenAccumulator.verifyMembership(spendWitness, uint256(spentTag), spendBlock.accumulatorValue, srsG2S),
            "Invalid spend membership proof"
        );

        exit.challenged = true;
        exit.processed = true;

        utxos[exit.utxoId].spent = true;

        emit ExitChallenged(exitId, msg.sender, spendingTxHash);
    }
}
