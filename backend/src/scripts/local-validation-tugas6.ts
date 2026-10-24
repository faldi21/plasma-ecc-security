/**
 * TUGAS_REPO_LANJUTAN.md Tugas 6 — LOCAL rehearsal (not Sepolia) against a
 * fresh throwaway Anvil deployment of the FINAL Jalur B contract (no
 * challengeExitWithSpendProof, reactive mode, watcher using
 * challengeExitWithSignedSpend — see Tugas 1-5 commits). NOT part of the
 * regular test suite. All addresses/keys below are either Anvil's public
 * default dev accounts or freshly generated throwaway values for this one
 * run — nothing here is the real deployment's secret or any production key.
 *
 * Required env vars (set by the caller):
 *   L1_RPC_URL, L2_RPC_URL (same URL for an all-local rehearsal; L1_RPC_URL
 *   = real Sepolia RPC and L2_RPC_URL = local Anvil for the real Tugas 6
 *   run — L1 and L2 are independent chains in production), ROOT_CHAIN_UTXO_NGUYEN_ADDRESS,
 *   PLASMA_CHAIN_UTXO_NGUYEN_ADDRESS, PLASMA_TOKEN_ADDRESS_NGUYEN,
 *   L1_OPERATOR_PRIVATE_KEY, L2_OPERATOR_PRIVATE_KEY, NGUYEN_SECRET_S,
 *   ATTACKER_PRIVATE_KEY, RECIPIENT_PRIVATE_KEY, HONEST_USER_PRIVATE_KEY
 *   Optional: SCENARIO1_DEPOSIT_AMOUNT_WEI, SCENARIO2_DEPOSIT_AMOUNT_WEI
 *   (default 100/50 tokens — override to fit real account balances).
 *
 * Prints a single JSON summary to stdout with every on-chain tx hash +
 * gasUsed captured along the way. No trapdoor/private key is included in
 * that summary.
 */
import {
  createPublicClient,
  createWalletClient,
  http,
  keccak256,
  encodePacked,
  parseEventLogs,
  type Address,
  type Hex,
} from 'viem';
import { privateKeyToAccount } from 'viem/accounts';

function requireEnv(name: string): string {
  const v = process.env[name];
  if (!v) throw new Error(`Missing required env var ${name}`);
  return v;
}

// Set BEFORE importing envConfig/PlasmaServiceUTXONguyen — dotenv (loaded by
// env.ts) does not clobber already-set process.env vars (same trick as
// benchmark-nguyen-exit-mode.ts).
process.env.SEPOLIA_RPC_URL = requireEnv('L1_RPC_URL');
process.env.L2_RPC_URL = requireEnv('L2_RPC_URL');
process.env.OPERATOR_PRIVATE_KEY = requireEnv('L1_OPERATOR_PRIVATE_KEY');
process.env.L2_OPERATOR_PRIVATE_KEY = requireEnv('L2_OPERATOR_PRIVATE_KEY');
process.env.ROOT_CHAIN_UTXO_NGUYEN_ADDRESS = requireEnv('ROOT_CHAIN_UTXO_NGUYEN_ADDRESS');
process.env.PLASMA_CHAIN_UTXO_NGUYEN_ADDRESS = requireEnv('PLASMA_CHAIN_UTXO_NGUYEN_ADDRESS');
process.env.PLASMA_TOKEN_ADDRESS_NGUYEN = requireEnv('PLASMA_TOKEN_ADDRESS_NGUYEN');
process.env.NGUYEN_SECRET_S = requireEnv('NGUYEN_SECRET_S');
process.env.NGUYEN_EXIT_MODE = 'reactive';

const { envConfig } = await import('../config/env.js');
const { rootChainUtxoNguyenAbi, erc20Abi, plasmaChainUtxoNguyenAbi } = await import('../config/abis.js');
const { PlasmaServiceUTXONguyen } = await import('../plasma/PlasmaServiceUTXONguyen.js');

function spentTag(utxoId: Hex): Hex {
  return keccak256(encodePacked(['bytes32', 'string'], [utxoId, 'SPENT']));
}

async function cast(method: string, params: unknown[] = []): Promise<unknown> {
  const res = await fetch(envConfig.SEPOLIA_RPC_URL, {
    method: 'POST',
    headers: { 'content-type': 'application/json' },
    body: JSON.stringify({ jsonrpc: '2.0', id: 1, method, params }),
  });
  const json = (await res.json()) as any;
  if (json.error) throw new Error(`${method} failed: ${json.error.message}`);
  return json.result;
}

// On local Anvil, warp time instantly (evm_increaseTime/evm_mine). On real
// Sepolia those RPC methods don't exist — fall back to actually sleeping
// out the real duration, since there's no way to skip real block time on a
// public chain.
async function fastForward(seconds: number) {
  try {
    await cast('evm_increaseTime', [seconds]);
    await cast('evm_mine', []);
  } catch {
    console.error(`[fastForward] evm_increaseTime unsupported (real chain) — sleeping ${seconds}s for real...`);
    await new Promise((r) => setTimeout(r, seconds * 1000));
  }
}

// Resolve the L1 chain id dynamically (same approach as
// PlasmaServiceUTXONguyen.create()) instead of hardcoding 31337 — this
// script must work identically whether L1 is a local Anvil (31337) or real
// Sepolia (11155111); a mismatched hardcoded id makes viem refuse to sign
// ("invalid chain id for signer").
const l1ChainIdProbe = createPublicClient({ transport: http(envConfig.SEPOLIA_RPC_URL) });
const l1ChainId = await l1ChainIdProbe.getChainId();

const l1Chain = {
  id: l1ChainId,
  name: 'script-l1',
  nativeCurrency: { decimals: 18, name: 'Ether', symbol: 'ETH' },
  rpcUrls: { default: { http: [envConfig.SEPOLIA_RPC_URL] } },
} as const;

// L1 and L2 are independent chains in production (real Sepolia + local
// Anvil) — only coincidentally the same chain in an all-local rehearsal.
// Never read L2 contract state through the L1 client or vice versa.
const publicClient = createPublicClient({ chain: l1Chain, transport: http(envConfig.SEPOLIA_RPC_URL) });
const l2PublicClient = createPublicClient({ transport: http(envConfig.L2_RPC_URL) });

const attacker = privateKeyToAccount(requireEnv('ATTACKER_PRIVATE_KEY') as Hex);
const recipient = privateKeyToAccount(requireEnv('RECIPIENT_PRIVATE_KEY') as Hex);
const honestUser = privateKeyToAccount(requireEnv('HONEST_USER_PRIVATE_KEY') as Hex);
const token = envConfig.PLASMA_TOKEN_ADDRESS_NGUYEN as Address;

function walletFor(account: ReturnType<typeof privateKeyToAccount>) {
  return createWalletClient({ account, chain: l1Chain, transport: http(envConfig.SEPOLIA_RPC_URL) });
}

interface TxRecord {
  label: string;
  hash: Hex;
  gasUsed: string;
  status: string;
}
const txLog: TxRecord[] = [];

async function record(label: string, hash: Hex) {
  const receipt = await publicClient.waitForTransactionReceipt({ hash });
  txLog.push({ label, hash, gasUsed: receipt.gasUsed.toString(), status: receipt.status });
  console.error(`[tx] ${label}: ${hash} (gasUsed=${receipt.gasUsed}, status=${receipt.status})`);
  return receipt;
}

async function depositAndMirror(
  service: InstanceType<typeof PlasmaServiceUTXONguyen>,
  depositor: ReturnType<typeof privateKeyToAccount>,
  amount: bigint,
  label: string
): Promise<Hex> {
  const wallet = walletFor(depositor);
  const approveHash = await wallet.writeContract({
    address: token,
    abi: erc20Abi,
    functionName: 'approve',
    args: [envConfig.ROOT_CHAIN_UTXO_NGUYEN_ADDRESS, amount],
  } as any);
  await record(`${label}: approve`, approveHash);

  const depositHash = await wallet.writeContract({
    address: envConfig.ROOT_CHAIN_UTXO_NGUYEN_ADDRESS,
    abi: rootChainUtxoNguyenAbi,
    functionName: 'deposit',
    args: [token, amount],
  } as any);
  const receipt = await record(`${label}: deposit`, depositHash);

  const depositedLog = parseEventLogs({
    abi: rootChainUtxoNguyenAbi,
    logs: receipt.logs,
    eventName: 'DepositCreated',
  })[0] as any;
  const depositUtxoId = depositedLog.args.utxoId as Hex;

  // Don't call service.createL2DepositUtxo() ourselves — service.create()
  // already started an L1 DepositCreated watcher (startL1EventMonitoring)
  // that will mirror this exact deposit automatically, same as a real
  // backend would. Calling it ourselves too would race that watcher for
  // the same on-chain createDepositUtxo tx (only one wins; L2 guards with
  // "Deposit already processed"). Poll the SERVICE's own bookkeeping
  // (getPendingCount), not just raw L2 state — the on-chain L2 write and
  // the service's in-memory addPending() aren't the same clock: this
  // script's own 500ms poll against L2 state can observe the mined tx
  // faster than the service's own (slower-polling) waitForTransactionReceipt
  // resolves and runs its addPending() line, so gating on chain state alone
  // raced submitBlock() ahead of the bookkeeping it depends on.
  // On real Sepolia the L1 watcher may take a while (its own polling
  // interval + Sepolia block time) to even notice the DepositCreated event
  // before mirroring to L2 — budget generously (60 x 1s = 60s).
  let mirrored = false;
  for (let i = 0; i < 60; i++) {
    const utxo = (await l2PublicClient.readContract({
      address: envConfig.PLASMA_CHAIN_UTXO_NGUYEN_ADDRESS,
      abi: plasmaChainUtxoNguyenAbi,
      functionName: 'utxos',
      args: [depositUtxoId],
    } as any)) as [Hex, Address, Address, bigint, bigint, boolean, Hex];
    const onChain = utxo[0] !== ('0x' + '0'.repeat(64)) && BigInt(utxo[0]) !== 0n;
    if (onChain && service.getPendingCount() > 0) {
      mirrored = true;
      break;
    }
    await new Promise((r) => setTimeout(r, 1000));
  }
  if (!mirrored) throw new Error(`${label}: deposit ${depositUtxoId} was not mirrored to L2 within timeout`);

  // Commit the deposit in its OWN block, separate from whatever happens to
  // it next (a transfer's spend-tag commit must land in a LATER block for
  // the fraud-exit scenario below to be meaningful — see script header).
  const blockResult = await service.submitBlock();
  await record(`${label}: submitBlock (commits deposit alone)`, blockResult.l1TxHash as Hex);

  return depositUtxoId;
}

/** Replicates PlasmaServiceUTXONguyen.transferUtxo's own input-selection
 * logic exactly (scan getUserUtxos, take unspent UTXOs of this token in
 * order until amount is covered). Building the signed message from
 * anything else risks a mismatch if the user has more than one eligible
 * UTXO (e.g. a leftover from a prior partial run) — the service always
 * recomputes inputUtxoIds itself from current L2 state, ignoring whatever
 * array the caller assumed, so the signature must match THAT selection. */
async function selectInputs(from: Address, amount: bigint): Promise<Hex[]> {
  const userUtxoIds = (await l2PublicClient.readContract({
    address: envConfig.PLASMA_CHAIN_UTXO_NGUYEN_ADDRESS,
    abi: plasmaChainUtxoNguyenAbi,
    functionName: 'getUserUtxos',
    args: [from],
  } as any)) as Hex[];

  const inputUtxoIds: Hex[] = [];
  let totalInput = 0n;
  for (const utxoId of userUtxoIds) {
    if (totalInput >= amount) break;
    const utxo = (await l2PublicClient.readContract({
      address: envConfig.PLASMA_CHAIN_UTXO_NGUYEN_ADDRESS,
      abi: plasmaChainUtxoNguyenAbi,
      functionName: 'utxos',
      args: [utxoId],
    } as any)) as [Hex, Address, Address, bigint, bigint, boolean, Hex];
    const [, , utxoToken, utxoAmount, , spent] = utxo;
    if (!spent && utxoToken.toLowerCase() === token.toLowerCase()) {
      inputUtxoIds.push(utxoId);
      totalInput += utxoAmount;
    }
  }
  if (totalInput < amount) throw new Error(`selectInputs: insufficient balance for ${from} (have ${totalInput}, need ${amount})`);
  return inputUtxoIds;
}

async function main() {
  const service = await PlasmaServiceUTXONguyen.create();
  service.stopAutoBlockSubmission();
  await new Promise((r) => setTimeout(r, 500)); // let initial L1 event subscriptions attach

  const results: Record<string, unknown> = {};

  // ===================== Scenario 1: repeat adversarial fraud-exit =====================
  console.error('\n=== Scenario 1: fraud exit on a spent deposit, reactive mode + watcher ===');
  const depositAmount = BigInt(process.env.SCENARIO1_DEPOSIT_AMOUNT_WEI || (100n * 10n ** 18n).toString());
  const d1 = await depositAndMirror(service, attacker, depositAmount, 'S1 attacker deposit');

  const nonce1 = (await l2PublicClient.readContract({
    address: envConfig.PLASMA_CHAIN_UTXO_NGUYEN_ADDRESS,
    abi: plasmaChainUtxoNguyenAbi,
    functionName: 'nonces',
    args: [attacker.address],
  } as any)) as bigint;
  // Mirror the service's own input selection exactly — see selectInputs()
  // docs. If attacker has more than d1 available (e.g. a leftover deposit
  // from an earlier interrupted run), this still produces exactly what the
  // service will use, change output included.
  const inputs1 = await selectInputs(attacker.address, depositAmount);
  let totalIn1 = 0n;
  for (const id of inputs1) {
    const u = (await l2PublicClient.readContract({
      address: envConfig.PLASMA_CHAIN_UTXO_NGUYEN_ADDRESS,
      abi: plasmaChainUtxoNguyenAbi,
      functionName: 'utxos',
      args: [id],
    } as any)) as [Hex, Address, Address, bigint, bigint, boolean, Hex];
    totalIn1 += u[3];
  }
  const change1 = totalIn1 - depositAmount;
  const outputs1 = change1 > 0n ? [recipient.address, attacker.address] : [recipient.address];
  const amounts1 = change1 > 0n ? [depositAmount, change1] : [depositAmount];
  const msgHash1 = keccak256(
    encodePacked(['bytes32[]', 'address[]', 'uint256[]', 'uint256'], [inputs1, outputs1, amounts1, nonce1])
  );
  const sig1 = await attacker.signMessage({ message: { raw: msgHash1 } });
  const transferResult = await service.transferUtxo(attacker.address, recipient.address, token, depositAmount, sig1);
  console.error(`S1 transfer (attacker -> recipient) on L2: ${transferResult.txHash}`);

  // let registerTransferUtxo's background L1 write for the recipient's output land
  await new Promise((r) => setTimeout(r, 3000));

  const blockResult1 = await service.submitBlock();
  await record('S1 submitBlock (commits spentTag(d1))', blockResult1.l1TxHash as Hex);

  // Attacker starts an exit against d1 using the STALE (pre-transfer) witness.
  const depositBlockNum1 = service.getUtxoBlockNumber(d1);
  if (depositBlockNum1 === null) throw new Error('d1 not tracked');
  const staleWitness = service.generateWitnessForBlock(d1, BigInt(depositBlockNum1));
  const attackerWallet = walletFor(attacker);
  const startExitHash1 = await attackerWallet.writeContract({
    address: envConfig.ROOT_CHAIN_UTXO_NGUYEN_ADDRESS,
    abi: rootChainUtxoNguyenAbi,
    functionName: 'startExit',
    args: [d1, BigInt(depositBlockNum1), { x: BigInt(staleWitness.x), y: BigInt(staleWitness.y) }],
  } as any);
  const startExitReceipt1 = await record('S1 attacker startExit (fraudulent)', startExitHash1);
  const exitStartedLog1 = parseEventLogs({
    abi: rootChainUtxoNguyenAbi,
    logs: startExitReceipt1.logs,
    eventName: 'ExitStarted',
  })[0] as any;
  const exitId1 = exitStartedLog1.args.exitId as Hex;

  // Watcher reacts to ExitStarted automatically; poll for the challenge.
  let challenged1 = false;
  for (let i = 0; i < 90 && !challenged1; i++) {
    await new Promise((r) => setTimeout(r, 2000));
    const exit = (await publicClient.readContract({
      address: envConfig.ROOT_CHAIN_UTXO_NGUYEN_ADDRESS,
      abi: rootChainUtxoNguyenAbi,
      functionName: 'getExit',
      args: [exitId1],
    } as any)) as any;
    challenged1 = exit.challenged;
  }
  results.scenario1_watcherChallengedFraudExit = challenged1;
  console.error(`S1 watcher challenged fraudulent exit: ${challenged1}`);

  // Attacker's finalizeExit must now revert.
  let finalizeReverted1 = false;
  try {
    const h = await attackerWallet.writeContract({
      address: envConfig.ROOT_CHAIN_UTXO_NGUYEN_ADDRESS,
      abi: rootChainUtxoNguyenAbi,
      functionName: 'finalizeExit',
      args: [exitId1],
    } as any);
    await publicClient.waitForTransactionReceipt({ hash: h });
  } catch {
    finalizeReverted1 = true;
  }
  results.scenario1_attackerFinalizeReverted = finalizeReverted1;
  console.error(`S1 attacker finalizeExit reverted: ${finalizeReverted1}`);

  // ===================== Scenario 3 (done here): honest exit of the transfer-output coin =====================
  console.error('\n=== Scenario 3: honest exit of the transfer-output coin (recipient) ===');
  const recipientUtxos = await service.getUserUtxos(recipient.address);
  const recipientUtxoId = recipientUtxos[recipientUtxos.length - 1];
  const recipientBlockNum = service.getUtxoBlockNumber(recipientUtxoId);
  if (recipientBlockNum === null) throw new Error('recipient output not tracked');
  const recipientWitness = service.generateWitnessForBlock(recipientUtxoId, BigInt(recipientBlockNum));
  const recipientWallet = walletFor(recipient);
  const startExitHash3 = await recipientWallet.writeContract({
    address: envConfig.ROOT_CHAIN_UTXO_NGUYEN_ADDRESS,
    abi: rootChainUtxoNguyenAbi,
    functionName: 'startExit',
    args: [recipientUtxoId, BigInt(recipientBlockNum), { x: BigInt(recipientWitness.x), y: BigInt(recipientWitness.y) }],
  } as any);
  const startExitReceipt3 = await record('S3 recipient startExit (honest)', startExitHash3);
  const exitId3 = (parseEventLogs({
    abi: rootChainUtxoNguyenAbi,
    logs: startExitReceipt3.logs,
    eventName: 'ExitStarted',
  })[0] as any).args.exitId as Hex;

  await fastForward(7 * 60 + 5); // past EXIT_PERIOD (7 minutes)

  const balBefore3 = (await publicClient.readContract({
    address: token,
    abi: erc20Abi,
    functionName: 'balanceOf',
    args: [recipient.address],
  } as any)) as bigint;

  const finalizeHash3 = await recipientWallet.writeContract({
    address: envConfig.ROOT_CHAIN_UTXO_NGUYEN_ADDRESS,
    abi: rootChainUtxoNguyenAbi,
    functionName: 'finalizeExit',
    args: [exitId3],
  } as any);
  await record('S3 recipient finalizeExit (honest)', finalizeHash3);

  const balAfter3 = (await publicClient.readContract({
    address: token,
    abi: erc20Abi,
    functionName: 'balanceOf',
    args: [recipient.address],
  } as any)) as bigint;
  results.scenario3_honestFinalizeIncreasedBalance = (balAfter3 - balBefore3).toString() === depositAmount.toString();
  console.error(`S3 recipient balance increased by exactly the transferred amount: ${results.scenario3_honestFinalizeIncreasedBalance}`);

  // ===================== Scenario 2: fake spend tag WITHOUT a signed tx =====================
  console.error('\n=== Scenario 2: malicious operator commits a fake spend tag, no signed tx exists ===');
  const d2Amount = BigInt(process.env.SCENARIO2_DEPOSIT_AMOUNT_WEI || (50n * 10n ** 18n).toString());
  const d2 = await depositAndMirror(service, honestUser, d2Amount, 'S2 honest user deposit');
  const d2BlockNum = service.getUtxoBlockNumber(d2);
  if (d2BlockNum === null) throw new Error('d2 not tracked');

  // d2 is NEVER actually transferred on L2 — honestUser never spends it.
  // A malicious operator nonetheless injects spentTag(d2) directly into the
  // accumulator and commits it straight to L1's submitBlock — bypassing
  // service.submitBlock()'s combined helper (which also advances L2's
  // createBlock() and would revert with "Nothing to process" here, since
  // nothing was ever queued on the L2 CONTRACT's own pendingUtxos; a
  // malicious operator has no reason to call that at all, they only need
  // the L1 accumulator commitment). The watcher's bookkeeping
  // (submittedBlocks) is updated manually to mirror exactly what a real
  // submitBlock() would have recorded, so checkPendingChallenges sees this
  // tag as "committed" (the scenario this test is about) while
  // signedSpendByUtxoId stays empty for d2 (no real transferUtxo ever ran).
  const fakeTag = spentTag(d2);
  (service as any).accumulator.add(fakeTag);
  const fakeAccVal = (service as any).accumulator.getValue();
  const fakeCumProd = (service as any).accumulator.getCumulativeProduct();
  const fakeL1Hash = await (service as any).l1WalletClient.writeContract({
    address: envConfig.ROOT_CHAIN_UTXO_NGUYEN_ADDRESS,
    abi: rootChainUtxoNguyenAbi,
    functionName: 'submitBlock',
    args: [{ x: BigInt(fakeAccVal.x), y: BigInt(fakeAccVal.y) }, 1n],
  } as any);
  await record('S2 malicious submitBlock (fake spentTag(d2), no signed spend on file)', fakeL1Hash as Hex);
  const fakeBlockNum = await service.getCurrentBlock();
  (service as any).submittedBlocks.push({
    blockNumber: Number(fakeBlockNum),
    cumulativeProduct: '0x' + fakeCumProd.toString(16).padStart(64, '0'),
    utxoIds: [fakeTag],
  });

  // Honest user starts a perfectly legitimate exit on d2 (never actually spent).
  const d2Witness = service.generateWitnessForBlock(d2, BigInt(d2BlockNum));
  const honestWallet = walletFor(honestUser);
  const startExitHash2 = await honestWallet.writeContract({
    address: envConfig.ROOT_CHAIN_UTXO_NGUYEN_ADDRESS,
    abi: rootChainUtxoNguyenAbi,
    functionName: 'startExit',
    args: [d2, BigInt(d2BlockNum), { x: BigInt(d2Witness.x), y: BigInt(d2Witness.y) }],
  } as any);
  const startExitReceipt2 = await record('S2 honest user startExit (genuinely honest)', startExitHash2);
  const exitId2 = (parseEventLogs({
    abi: rootChainUtxoNguyenAbi,
    logs: startExitReceipt2.logs,
    eventName: 'ExitStarted',
  })[0] as any).args.exitId as Hex;

  // Give the watcher a chance to (wrongly) try challenging — it must not.
  // Generous budget on real Sepolia (event-detection latency).
  await new Promise((r) => setTimeout(r, 60000));
  const exit2BeforeFinalize = (await publicClient.readContract({
    address: envConfig.ROOT_CHAIN_UTXO_NGUYEN_ADDRESS,
    abi: rootChainUtxoNguyenAbi,
    functionName: 'getExit',
    args: [exitId2],
  } as any)) as any;
  results.scenario2_fakeSpendTagDidNotChallenge = exit2BeforeFinalize.challenged === false;
  console.error(`S2 exit NOT challenged by fake spend tag (no signed tx on file): ${results.scenario2_fakeSpendTagDidNotChallenge}`);

  await fastForward(7 * 60 + 5);
  const balBefore2 = (await publicClient.readContract({
    address: token,
    abi: erc20Abi,
    functionName: 'balanceOf',
    args: [honestUser.address],
  } as any)) as bigint;
  const finalizeHash2 = await honestWallet.writeContract({
    address: envConfig.ROOT_CHAIN_UTXO_NGUYEN_ADDRESS,
    abi: rootChainUtxoNguyenAbi,
    functionName: 'finalizeExit',
    args: [exitId2],
  } as any);
  await record('S2 honest user finalizeExit (must succeed)', finalizeHash2);
  const balAfter2 = (await publicClient.readContract({
    address: token,
    abi: erc20Abi,
    functionName: 'balanceOf',
    args: [honestUser.address],
  } as any)) as bigint;
  results.scenario2_honestExitFinalized = (balAfter2 - balBefore2).toString() === d2Amount.toString();
  console.error(`S2 honest exit finalized correctly: ${results.scenario2_honestExitFinalized}`);

  // ===================== Scenario 4 (Tugas 4): malicious operator via the registry path =====================
  // TUGAS_REPO_LANJUTAN_2.md Tugas 1 added reactiveMode=true to this
  // deployment — syncUtxoSpent and challengeExitSimple must now both revert
  // on-chain, closing the trust-the-operator registry path entirely. Uses
  // an explicit `gas` override on each call so viem skips client-side
  // eth_estimateGas (which would itself throw for a call guaranteed to
  // revert) and actually broadcasts — giving us a real mined tx hash with
  // status 'reverted' to record, per the task's own requirement.
  console.error('\n=== Scenario 4: malicious operator tries the registry path (reactiveMode=true) ===');
  const d4Amount = BigInt(process.env.SCENARIO4_DEPOSIT_AMOUNT_WEI || (25n * 10n ** 18n).toString());
  const d4 = await depositAndMirror(service, honestUser, d4Amount, 'S4 honest user deposit');
  const d4BlockNum = service.getUtxoBlockNumber(d4);
  if (d4BlockNum === null) throw new Error('d4 not tracked');
  const d4Witness = service.generateWitnessForBlock(d4, BigInt(d4BlockNum));
  const honestWallet4 = walletFor(honestUser);
  const startExitHash4 = await honestWallet4.writeContract({
    address: envConfig.ROOT_CHAIN_UTXO_NGUYEN_ADDRESS,
    abi: rootChainUtxoNguyenAbi,
    functionName: 'startExit',
    args: [d4, BigInt(d4BlockNum), { x: BigInt(d4Witness.x), y: BigInt(d4Witness.y) }],
  } as any);
  const startExitReceipt4 = await record('S4 honest user startExit', startExitHash4);
  const exitId4 = (parseEventLogs({
    abi: rootChainUtxoNguyenAbi,
    logs: startExitReceipt4.logs,
    eventName: 'ExitStarted',
  })[0] as any).args.exitId as Hex;

  const syncHash4 = await (service as any).l1WalletClient.writeContract({
    address: envConfig.ROOT_CHAIN_UTXO_NGUYEN_ADDRESS,
    abi: rootChainUtxoNguyenAbi,
    functionName: 'syncUtxoSpent',
    args: [d4, keccak256(encodePacked(['string'], ['operator-lie']))],
    gas: 100000n,
  } as any);
  const syncReceipt4 = await record('S4 operator syncUtxoSpent on honest UTXO (must revert)', syncHash4 as Hex);
  results.scenario4_syncUtxoSpentReverted = syncReceipt4.status === 'reverted';
  console.error(`S4 syncUtxoSpent reverted: ${results.scenario4_syncUtxoSpentReverted}`);

  const challengeHash4 = await (service as any).l1WalletClient.writeContract({
    address: envConfig.ROOT_CHAIN_UTXO_NGUYEN_ADDRESS,
    abi: rootChainUtxoNguyenAbi,
    functionName: 'challengeExitSimple',
    args: [exitId4],
    gas: 100000n,
  } as any);
  const challengeReceipt4 = await record('S4 challengeExitSimple on honest exit (must revert)', challengeHash4 as Hex);
  results.scenario4_challengeExitSimpleReverted = challengeReceipt4.status === 'reverted';
  console.error(`S4 challengeExitSimple reverted: ${results.scenario4_challengeExitSimpleReverted}`);

  await fastForward(7 * 60 + 5);
  const balBefore4 = (await publicClient.readContract({
    address: token,
    abi: erc20Abi,
    functionName: 'balanceOf',
    args: [honestUser.address],
  } as any)) as bigint;
  const finalizeHash4 = await honestWallet4.writeContract({
    address: envConfig.ROOT_CHAIN_UTXO_NGUYEN_ADDRESS,
    abi: rootChainUtxoNguyenAbi,
    functionName: 'finalizeExit',
    args: [exitId4],
  } as any);
  await record('S4 honest user finalizeExit (must succeed after operator malice failed)', finalizeHash4);
  const balAfter4 = (await publicClient.readContract({
    address: token,
    abi: erc20Abi,
    functionName: 'balanceOf',
    args: [honestUser.address],
  } as any)) as bigint;
  results.scenario4_honestExitFinalizedDespiteOperatorMalice =
    (balAfter4 - balBefore4).toString() === d4Amount.toString();
  console.error(`S4 honest exit finalized despite operator malice: ${results.scenario4_honestExitFinalizedDespiteOperatorMalice}`);

  console.log(JSON.stringify({ results, txLog }, null, 2));
  process.exit(0);
}

main().catch((err) => {
  console.error('FATAL:', err);
  process.exit(1);
});
