// SPDX-License-Identifier: MIT
pragma solidity ^0.8.30;

import "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import "@openzeppelin/contracts/utils/ReentrancyGuard.sol";
import "@openzeppelin/contracts/access/Ownable.sol";
import {ECDSA} from "@openzeppelin/contracts/utils/cryptography/ECDSA.sol";
import {MessageHashUtils} from "@openzeppelin/contracts/utils/cryptography/MessageHashUtils.sol";
import "./libraries/NguyenAccumulator.sol";

/**
 * @title RootChainUTXONguyen
 * @dev Jalur B of Paper 2 — L1 bridge using the pairing-based (Nguyen)
 * accumulator instead of the additive ECC accumulator (ECCAccumulator.sol,
 * vacuous — see docs/paper2-security-qa.md) or the Merkle gate added in
 * Jalur A (RootChainUTXO.sol, sound but O(log n) proof size).
 *
 * This contract is a standalone alternative, not a modification of
 * RootChainUTXO.sol — it exists to let Paper 2 compare all three exit-gate
 * strategies independently: ECC (unsound), Merkle (sound, O(log n)), Nguyen
 * (sound, O(1)). See conversation/commit notes for the trust-model decision:
 * the trapdoor `s` is generated once by the operator and held permanently by
 * the backend — it is never published or transmitted on-chain. Only the
 * derived public parameter `srsG2S = s*G2` is stored here, which reveals
 * nothing about `s` under the discrete log assumption.
 *
 * UTXO Model (same as RootChainUTXO.sol):
 * - Setiap deposit membuat UTXO unik
 * - Transfer di L2 consume UTXO lama, create UTXO baru
 * - Hanya unspent UTXO yang bisa di-withdraw
 * - Mencegah double-spending
 */
contract RootChainUTXONguyen is ReentrancyGuard, Ownable {
    using SafeERC20 for IERC20;

    // ============ STRUCTS ============

    struct PlasmaBlock {
        uint256 blockNumber;
        NguyenAccumulator.G1Point accumulatorValue;
        uint256 timestamp;
        address operator;
        uint256 transactionCount;
    }

    struct UTXO {
        bytes32 utxoId;         // Unique identifier
        address owner;          // Current owner
        address token;          // Token address (address(0) for ETH)
        uint256 amount;         // Amount in this UTXO
        uint256 createdInBlock; // Block where UTXO was created
        bool spent;             // Whether UTXO has been spent on L2
        bool exited;            // Whether UTXO has been exited (withdrawn)
    }

    struct Exit {
        address owner;
        bytes32 utxoId;
        address token;
        uint256 amount;
        uint256 blockNumber;
        uint256 exitTime;
        bool processed;
        bool challenged;
    }

    // ============ STATE VARIABLES ============

    // Block tracking
    mapping(uint256 => PlasmaBlock) public plasmaBlocks;
    uint256 public currentPlasmaBlock;

    // UTXO tracking
    mapping(bytes32 => UTXO) public utxos;
    mapping(address => bytes32[]) public userUtxos;
    uint256 public depositNonce;

    // Exit tracking
    mapping(bytes32 => Exit) public exits;
    mapping(bytes32 => bool) public exitedUtxos;

    /// @dev Public setup parameter srsG2S = s*G2, published once at
    /// construction. `s` itself is never stored on-chain — only the operator
    /// backend holds it, off-chain, forever (see file-level docs).
    NguyenAccumulator.G2Point public srsG2S;

    // Config
    uint256 public constant EXIT_PERIOD = 7 minutes;      // For testing (production: 7 days)
    uint256 public constant CHALLENGE_PERIOD = 4 minutes; // For testing (production: 3 days)

    address public plasmaOperator;
    bool public isPlasmaActive;

    /// @dev Locked at deploy time, per TUGAS_REPO_LANJUTAN_2.md Tugas 1 —
    /// see RootChainUTXO.sol's identical flag for the full rationale. When
    /// true, syncUtxoSpent and challengeExitSimple (the registry-trust
    /// path) are disabled; double-exit defense relies entirely on
    /// challengeExitWithSignedSpend. When false (preventive), behavior is
    /// unchanged: the operator is trusted to call syncUtxoSpent honestly.
    bool public immutable reactiveMode;

    // ============ EVENTS ============

    event DepositCreated(
        bytes32 indexed utxoId,
        address indexed user,
        address indexed token,
        uint256 amount,
        uint256 depositNonce
    );

    event BlockSubmitted(
        uint256 indexed blockNumber,
        NguyenAccumulator.G1Point accumulatorValue
    );

    event UtxoSpentSynced(
        bytes32 indexed utxoId,
        bytes32 indexed spendingTxHash
    );

    event TransferUtxoRegistered(
        bytes32 indexed utxoId,
        address indexed user,
        address indexed token,
        uint256 amount
    );

    event ExitStarted(
        bytes32 indexed exitId,
        address indexed user,
        uint256 amount,
        bytes32 indexed utxoId
    );

    event ExitFinalized(
        bytes32 indexed exitId,
        address indexed user,
        uint256 amount
    );

    event ExitChallenged(
        bytes32 indexed exitId,
        address indexed challenger,
        bytes32 spendingTxHash
    );

    // ============ MODIFIERS ============

    modifier onlyOperator() {
        require(msg.sender == plasmaOperator, "Only operator");
        _;
    }

    modifier plasmaActive() {
        require(isPlasmaActive, "Plasma chain not active");
        _;
    }

    // ============ CONSTRUCTOR ============

    /**
     * @param _operator Address of the operator/relay.
     * @param _srsG2S The public setup parameter s*G2, computed off-chain by
     * the operator once (using an audited BN254 library) after generating
     * and permanently retaining the secret trapdoor `s`.
     * @param _reactiveMode See the `reactiveMode` field docs above. Locked
     * for the lifetime of this deployment.
     */
    constructor(address _operator, NguyenAccumulator.G2Point memory _srsG2S, bool _reactiveMode) Ownable(msg.sender) {
        plasmaOperator = _operator;
        isPlasmaActive = true;
        srsG2S = _srsG2S;
        reactiveMode = _reactiveMode;
    }

    // ============ DEPOSIT FUNCTIONS ============

    function deposit(address token, uint256 amount) external nonReentrant plasmaActive returns (bytes32) {
        require(amount > 0, "Amount must be greater than 0");
        require(token != address(0), "Use depositETH for ETH");

        IERC20(token).safeTransferFrom(msg.sender, address(this), amount);

        bytes32 utxoId = _createDepositUtxo(msg.sender, token, amount);

        return utxoId;
    }

    function depositETH() external payable nonReentrant plasmaActive returns (bytes32) {
        require(msg.value > 0, "Must send ETH");

        bytes32 utxoId = _createDepositUtxo(msg.sender, address(0), msg.value);

        return utxoId;
    }

    function _createDepositUtxo(
        address user,
        address token,
        uint256 amount
    ) internal returns (bytes32) {
        depositNonce++;

        bytes32 utxoId = keccak256(abi.encodePacked(
            user,
            token,
            amount,
            depositNonce,
            block.timestamp,
            block.number
        ));

        utxos[utxoId] = UTXO({
            utxoId: utxoId,
            owner: user,
            token: token,
            amount: amount,
            createdInBlock: 0,
            spent: false,
            exited: false
        });

        userUtxos[user].push(utxoId);

        emit DepositCreated(utxoId, user, token, amount, depositNonce);

        return utxoId;
    }

    // ============ BLOCK SUBMISSION ============

    /**
     * @dev Submit block from the Plasma operator. `accumulatorValue` is the
     * pairing accumulator's current commitment (g1^(prod(x_i+s))) over every
     * element accumulated so far — computed off-chain by the operator, who
     * holds `s`.
     */
    function submitBlock(
        NguyenAccumulator.G1Point memory accumulatorValue,
        uint256 transactionCount
    ) external onlyOperator {
        currentPlasmaBlock++;

        plasmaBlocks[currentPlasmaBlock] = PlasmaBlock({
            blockNumber: currentPlasmaBlock,
            accumulatorValue: accumulatorValue,
            timestamp: block.timestamp,
            operator: msg.sender,
            transactionCount: transactionCount
        });

        emit BlockSubmitted(currentPlasmaBlock, accumulatorValue);
    }

    function syncUtxoSpent(
        bytes32 utxoId,
        bytes32 spendingTxHash
    ) external onlyOperator {
        require(!reactiveMode, "Disabled in reactive mode");

        UTXO storage utxo = utxos[utxoId];
        require(utxo.utxoId != bytes32(0), "UTXO does not exist");
        require(!utxo.spent, "UTXO already marked as spent");

        utxo.spent = true;

        emit UtxoSpentSynced(utxoId, spendingTxHash);
    }

    /**
     * @dev Register an L1 record for a UTXO created by an L2 transfer output.
     * deposit()/depositETH() are the only other way a UTXO record gets
     * created here — an L2 transfer's output otherwise has no L1 presence
     * at all, so its owner would have no way to ever startExit it. Called
     * by the operator right after a transfer's L2 tx confirms.
     */
    function registerTransferUtxo(
        bytes32 utxoId,
        address user,
        address token,
        uint256 amount
    ) external onlyOperator {
        require(utxos[utxoId].utxoId == bytes32(0), "UTXO already registered");
        require(user != address(0), "Invalid user");
        require(amount > 0, "Invalid amount");

        utxos[utxoId] = UTXO({
            utxoId: utxoId,
            owner: user,
            token: token,
            amount: amount,
            createdInBlock: 0,
            spent: false,
            exited: false
        });

        userUtxos[user].push(utxoId);

        emit TransferUtxoRegistered(utxoId, user, token, amount);
    }

    // ============ EXIT FUNCTIONS ============

    /**
     * @dev Start exit process for a UTXO. `witness` is a single G1Point
     * (64 bytes, O(1) — same proof size as the vacuous ECC scheme) proving
     * membership via NguyenAccumulator.verifyMembership, which is sound
     * under the q-SDH assumption (see NguyenAccumulator.sol docs).
     */
    function startExit(
        bytes32 utxoId,
        uint256 blockNumber,
        NguyenAccumulator.G1Point memory witness
    ) external nonReentrant {
        UTXO storage utxo = utxos[utxoId];

        require(utxo.utxoId != bytes32(0), "UTXO does not exist");
        require(utxo.owner == msg.sender, "Not UTXO owner");
        require(!utxo.spent, "UTXO already spent on L2");
        require(!utxo.exited, "UTXO already exited");
        require(!exitedUtxos[utxoId], "UTXO already has pending exit");
        require(blockNumber <= currentPlasmaBlock, "Invalid block number");

        PlasmaBlock storage plasmaBlock = plasmaBlocks[blockNumber];

        require(
            NguyenAccumulator.verifyMembership(witness, uint256(utxoId), plasmaBlock.accumulatorValue, srsG2S),
            "Invalid membership proof"
        );

        bytes32 exitId = keccak256(abi.encodePacked(
            msg.sender,
            utxoId,
            blockNumber,
            block.timestamp
        ));

        require(exits[exitId].owner == address(0), "Exit already exists");

        exits[exitId] = Exit({
            owner: msg.sender,
            utxoId: utxoId,
            token: utxo.token,
            amount: utxo.amount,
            blockNumber: blockNumber,
            exitTime: block.timestamp + EXIT_PERIOD,
            processed: false,
            challenged: false
        });

        exitedUtxos[utxoId] = true;

        emit ExitStarted(exitId, msg.sender, utxo.amount, utxoId);
    }

    function finalizeExit(bytes32 exitId) external nonReentrant {
        Exit storage exit = exits[exitId];

        require(exit.owner == msg.sender, "Not exit owner");
        require(!exit.processed, "Exit already processed");
        require(!exit.challenged, "Exit was challenged");
        require(block.timestamp >= exit.exitTime, "Exit period not ended");

        exit.processed = true;
        utxos[exit.utxoId].exited = true;

        if (exit.token == address(0)) {
            (bool success, ) = payable(exit.owner).call{value: exit.amount}("");
            require(success, "ETH transfer failed");
        } else {
            IERC20(exit.token).safeTransfer(exit.owner, exit.amount);
        }

        emit ExitFinalized(exitId, exit.owner, exit.amount);
    }

    /**
     * @dev Challenge exit with a spending tx signed by the UTXO's owner,
     * fixing the gap in the removed, unauthenticated
     * `challengeExitWithSpendProof`: that function
     * only proves an operator *committed* a spend tag, which a malicious
     * operator can fabricate for a UTXO that was never actually spent,
     * letting it cancel any honest exit. This function additionally
     * requires the actual signed spending transaction and verifies:
     *   1. `exit.utxoId` is one of the tx's declared inputs (binding) —
     *      without this, a signed tx that spends some OTHER UTXO of the
     *      same owner could be replayed to challenge an unrelated exit;
     *   2. the tx was signed by `exit.owner` (the UTXO's recorded owner,
     *      identical to the L2 signer by construction — see
     *      registerTransferUtxo/startExit and TUGAS_REPO_P7_T1 B0.3);
     *   3. `spentLeaf = keccak256(exit.utxoId, "SPENT")` is a member of
     *      the accumulator at `spendBlockNumber > exit.blockNumber` —
     *      proving the spend was actually published after the exit
     *      started, not merely signed-but-never-submitted.
     * `txHash` is recomputed here with the exact same formula L2 uses
     * (PlasmaChainUTXONguyen.sol's transferUtxo) so a signature valid
     * there is valid here; see TUGAS_REPO_P7_T1 B1 for why this now
     * replaces the "operator jujur" assumption with ECDSA unforgeability.
     *
     * `challengeExitWithSpendProof` has been removed from this production
     * contract per TUGAS_REPO_LANJUTAN.md Tugas 1 — while callable, it let a
     * malicious operator fabricate a spend tag for an unspent UTXO and
     * cancel any honest exit, regardless of this function's existence. A
     * verbatim copy is kept for gas benchmarking only, on a test-only
     * derived contract that is never deployed — see
     * test/legacy/LegacyChallengeExitWithSpendProof.sol.
     */
    function challengeExitWithSignedSpend(
        bytes32 exitId,
        bytes32[] calldata inputUtxoIds,
        address[] calldata outputOwners,
        uint256[] calldata outputAmounts,
        uint256 nonce,
        bytes calldata signature,
        uint256 spendBlockNumber,
        NguyenAccumulator.G1Point memory spendWitness
    ) external {
        Exit storage exit = exits[exitId];

        require(!exit.processed, "Exit already processed");
        require(!exit.challenged, "Exit already challenged");
        require(block.timestamp < exit.exitTime, "Challenge period ended");

        require(spendBlockNumber > exit.blockNumber, "Spend must be after creation");
        require(spendBlockNumber <= currentPlasmaBlock, "Invalid spend block");

        bool utxoIsAnInput = false;
        for (uint256 i = 0; i < inputUtxoIds.length; i++) {
            if (inputUtxoIds[i] == exit.utxoId) {
                utxoIsAnInput = true;
                break;
            }
        }
        require(utxoIsAnInput, "Signed tx does not spend this UTXO");

        bytes32 txHash = keccak256(abi.encodePacked(inputUtxoIds, outputOwners, outputAmounts, nonce));
        address signer = ECDSA.recover(MessageHashUtils.toEthSignedMessageHash(txHash), signature);
        require(signer == exit.owner, "Signature not from UTXO owner");

        PlasmaBlock storage spendBlock = plasmaBlocks[spendBlockNumber];
        bytes32 spentTag = keccak256(abi.encodePacked(exit.utxoId, "SPENT"));

        require(
            NguyenAccumulator.verifyMembership(spendWitness, uint256(spentTag), spendBlock.accumulatorValue, srsG2S),
            "Invalid spend membership proof"
        );

        exit.challenged = true;
        exit.processed = true;

        utxos[exit.utxoId].spent = true;

        emit ExitChallenged(exitId, msg.sender, txHash);
    }

    /**
     * @dev Simple challenge if operator already synced UTXO as spent.
     * Disabled in reactive mode — see RootChainUTXO.challengeExitSimple for
     * the rationale (identical here).
     */
    function challengeExitSimple(bytes32 exitId) external {
        require(!reactiveMode, "Disabled in reactive mode");

        Exit storage exit = exits[exitId];
        UTXO storage utxo = utxos[exit.utxoId];

        require(!exit.processed, "Exit already processed");
        require(!exit.challenged, "Exit already challenged");
        require(block.timestamp < exit.exitTime, "Challenge period ended");
        require(utxo.spent, "UTXO not marked as spent");

        exit.challenged = true;
        exit.processed = true;

        emit ExitChallenged(exitId, msg.sender, bytes32(0));
    }

    // ============ VIEW FUNCTIONS ============

    function getUtxo(bytes32 utxoId) external view returns (UTXO memory) {
        return utxos[utxoId];
    }

    function getUserUtxos(address user) external view returns (bytes32[] memory) {
        return userUtxos[user];
    }

    function getExit(bytes32 exitId) external view returns (Exit memory) {
        return exits[exitId];
    }

    function canExit(bytes32 utxoId) external view returns (bool, string memory) {
        UTXO storage utxo = utxos[utxoId];

        if (utxo.utxoId == bytes32(0)) {
            return (false, "UTXO does not exist");
        }
        if (utxo.spent) {
            return (false, "UTXO already spent on L2");
        }
        if (utxo.exited) {
            return (false, "UTXO already exited");
        }
        if (exitedUtxos[utxoId]) {
            return (false, "UTXO has pending exit");
        }

        return (true, "Can exit");
    }

    // ============ ADMIN FUNCTIONS ============

    function pausePlasma() external onlyOwner {
        isPlasmaActive = false;
    }

    function resumePlasma() external onlyOwner {
        isPlasmaActive = true;
    }

    function updateOperator(address newOperator) external onlyOwner {
        require(newOperator != address(0), "Invalid operator");
        plasmaOperator = newOperator;
    }
}
