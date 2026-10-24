/**
 * TUGAS_REPO_LANJUTAN_2.md Tugas 2, step 3 — "ukur lokal setara" for
 * challengeExitWithSignedSpend: same 1-input/1-output shape as the Sepolia
 * tx being explained (0xcfa7c1a5...aacf9), but measured as a REAL standalone
 * transaction against a fresh local Anvil deployment (reads receipt.gasUsed
 * from an actual mined tx), NOT gasleft() inside a forge test. Deposit,
 * submitBlock, startExit, submitBlock(spend), and the challenge call are
 * each their own separate transaction — exactly like Sepolia — so every
 * storage slot the challenge call touches starts COLD, unlike
 * SignedSpendChallengeGasBenchmark.t.sol's gasleft() measurement where all
 * of that state was already warmed by earlier calls inside the same test
 * function/transaction context.
 *
 * NOT part of the regular test suite — one-off, run manually:
 *   cd backend && npx tsx src/scripts/local-gas-benchmark-tugas2.ts
 * against a running local Anvil (see anvil.sh start). Deploys its OWN fresh
 * RootChainUTXONguyen + PlasmaToken — does not touch the project's existing
 * .env addresses or any persisted Anvil state beyond normal tx execution.
 */
import { readFileSync } from 'fs';
import { fileURLToPath } from 'url';
import { dirname, join } from 'path';
import {
  createPublicClient,
  createWalletClient,
  http,
  keccak256,
  encodePacked,
  type Hex,
} from 'viem';
import { privateKeyToAccount } from 'viem/accounts';
import { NguyenAccumulatorService } from '../accumulator/NguyenAccumulatorService.js';

const __filename = fileURLToPath(import.meta.url);
const __dirname = dirname(__filename);
const REPO_ROOT = join(__dirname, '../../../');

function loadArtifact(relPath: string): { abi: any; bytecode: Hex } {
  const artifact = JSON.parse(readFileSync(join(REPO_ROOT, relPath), 'utf-8'));
  return { abi: artifact.abi, bytecode: artifact.bytecode.object as Hex };
}

// Anvil's standard default accounts (well-funded on any anvil instance,
// fresh or restored) — deliberately NOT the project's .env deployer/operator
// keys, to keep this throwaway deployment isolated from the real one.
const DEPLOYER_PK = '0xac0974bec39a17e36ba4a6b4d238ff944bacb478cbed5efcae784d7bf4f2ff80' as Hex;
const USER1_PK = '0x59c6995e998f97a5a0044966f0945389dc9e86dae88c7a8412f4603b6b78690d' as Hex;
const USER2_ADDRESS = '0x3C44CdDdB6a900fa2b585dd299e03d12FA4293BC' as const;

const RPC_URL = process.env.L2_RPC_URL || 'http://127.0.0.1:8645';

async function main() {
  const chain = {
    id: 31337,
    name: 'local-anvil',
    nativeCurrency: { decimals: 18, name: 'Ether', symbol: 'ETH' },
    rpcUrls: { default: { http: [RPC_URL] } },
  } as const;

  const publicClient = createPublicClient({ chain, transport: http(RPC_URL) });
  const deployer = privateKeyToAccount(DEPLOYER_PK);
  const user1 = privateKeyToAccount(USER1_PK);
  const deployerWallet = createWalletClient({ account: deployer, chain, transport: http(RPC_URL) });
  const user1Wallet = createWalletClient({ account: user1, chain, transport: http(RPC_URL) });

  console.error(`[bench] RPC=${RPC_URL} deployer=${deployer.address} user1=${user1.address}`);

  // Fresh trapdoor s for this throwaway deployment — never reused, never
  // persisted, matches how a real deployment's NGUYEN_SECRET_S originates.
  const accumulator = new NguyenAccumulatorService();
  const srsG2S = accumulator.getSrsG2S();

  const tokenArtifact = loadArtifact('out/PlasmaToken.sol/PlasmaToken.json');
  const rootChainArtifact = loadArtifact('out/RootChainUTXONguyen.sol/RootChainUTXONguyen.json');

  const tokenDeployHash = await deployerWallet.deployContract({
    abi: tokenArtifact.abi,
    bytecode: tokenArtifact.bytecode,
    args: ['Bench Token', 'BENCH', 1_000_000n * 10n ** 18n],
  });
  const tokenReceipt = await publicClient.waitForTransactionReceipt({ hash: tokenDeployHash });
  const tokenAddress = tokenReceipt.contractAddress!;
  console.error(`[bench] PlasmaToken deployed at ${tokenAddress} (gasUsed=${tokenReceipt.gasUsed})`);

  const rootChainDeployHash = await deployerWallet.deployContract({
    abi: rootChainArtifact.abi,
    bytecode: rootChainArtifact.bytecode,
    args: [
      deployer.address,
      { x1: BigInt(srsG2S.x1), x0: BigInt(srsG2S.x0), y1: BigInt(srsG2S.y1), y0: BigInt(srsG2S.y0) },
      true, // reactiveMode — matches the live Sepolia deployment this is explaining
    ],
  });
  const rootChainReceipt = await publicClient.waitForTransactionReceipt({ hash: rootChainDeployHash });
  const rootChainAddress = rootChainReceipt.contractAddress!;
  console.error(`[bench] RootChainUTXONguyen deployed at ${rootChainAddress} (gasUsed=${rootChainReceipt.gasUsed})`);

  // Fund user1 and approve+deposit 1 token unit worth 2e18 (matches the
  // Sepolia tx's decoded outputAmounts[0] = 2e18 exactly).
  const DEPOSIT_AMOUNT = 2_000_000_000_000_000_000n; // 2e18
  const transferHash = await deployerWallet.writeContract({
    address: tokenAddress,
    abi: tokenArtifact.abi,
    functionName: 'transfer',
    args: [user1.address, DEPOSIT_AMOUNT],
  });
  await publicClient.waitForTransactionReceipt({ hash: transferHash });

  const approveHash = await user1Wallet.writeContract({
    address: tokenAddress,
    abi: tokenArtifact.abi,
    functionName: 'approve',
    args: [rootChainAddress, DEPOSIT_AMOUNT],
  });
  await publicClient.waitForTransactionReceipt({ hash: approveHash });

  // --- Step 1: deposit (own tx) ---
  const depositHash = await user1Wallet.writeContract({
    address: rootChainAddress,
    abi: rootChainArtifact.abi,
    functionName: 'deposit',
    args: [tokenAddress, DEPOSIT_AMOUNT],
  });
  const depositReceipt = await publicClient.waitForTransactionReceipt({ hash: depositHash });
  const depositLog = depositReceipt.logs.find(
    (l) => l.address.toLowerCase() === rootChainAddress.toLowerCase() && l.topics.length === 4,
  );
  if (!depositLog) throw new Error('DepositCreated log not found');
  const utxoId = depositLog.topics[1] as Hex;
  console.error(`[bench] deposit utxoId=${utxoId} (gasUsed=${depositReceipt.gasUsed})`);

  // --- Step 2: submitBlock with the deposit accumulated (own tx) ---
  accumulator.add(utxoId);
  const depositAcc = accumulator.getValue();
  const submit1Hash = await deployerWallet.writeContract({
    address: rootChainAddress,
    abi: rootChainArtifact.abi,
    functionName: 'submitBlock',
    args: [{ x: BigInt(depositAcc.x), y: BigInt(depositAcc.y) }, 1n],
  });
  const submit1Receipt = await publicClient.waitForTransactionReceipt({ hash: submit1Hash });
  const depositBlock = await publicClient.readContract({
    address: rootChainAddress,
    abi: rootChainArtifact.abi,
    functionName: 'currentPlasmaBlock',
  });
  console.error(`[bench] submitBlock(deposit) block=${depositBlock} (gasUsed=${submit1Receipt.gasUsed})`);

  // --- Step 3: startExit (own tx) ---
  const witness = accumulator.generateWitness(utxoId);
  const startExitHash = await user1Wallet.writeContract({
    address: rootChainAddress,
    abi: rootChainArtifact.abi,
    functionName: 'startExit',
    args: [utxoId, depositBlock, { x: BigInt(witness.x), y: BigInt(witness.y) }],
  });
  const startExitReceipt = await publicClient.waitForTransactionReceipt({ hash: startExitHash });
  const exitBlockTimestamp = (await publicClient.getBlock({ blockHash: startExitReceipt.blockHash })).timestamp;
  const exitId = keccak256(
    encodePacked(
      ['address', 'bytes32', 'uint256', 'uint256'],
      [user1.address, utxoId, depositBlock, exitBlockTimestamp],
    ),
  );
  console.error(`[bench] startExit exitId=${exitId} (gasUsed=${startExitReceipt.gasUsed})`);

  // --- Build the signed 1-in/1-out spend, exact production formula ---
  const inputs: Hex[] = [utxoId];
  const outputs: readonly [`0x${string}`] = [USER2_ADDRESS];
  const amounts: bigint[] = [DEPOSIT_AMOUNT];
  const nonce = 0n;
  const txHash = keccak256(
    encodePacked(['bytes32[]', 'address[]', 'uint256[]', 'uint256'], [inputs, outputs, amounts, nonce]),
  );
  const signature = await user1.signMessage({ message: { raw: txHash } });

  // --- Step 4: submitBlock with spentTag accumulated (own tx) ---
  const spentTag = keccak256(encodePacked(['bytes32', 'string'], [utxoId, 'SPENT']));
  accumulator.add(spentTag);
  const spendAcc = accumulator.getValue();
  const submit2Hash = await deployerWallet.writeContract({
    address: rootChainAddress,
    abi: rootChainArtifact.abi,
    functionName: 'submitBlock',
    args: [{ x: BigInt(spendAcc.x), y: BigInt(spendAcc.y) }, 1n],
  });
  const submit2Receipt = await publicClient.waitForTransactionReceipt({ hash: submit2Hash });
  const spendBlock = await publicClient.readContract({
    address: rootChainAddress,
    abi: rootChainArtifact.abi,
    functionName: 'currentPlasmaBlock',
  });
  console.error(`[bench] submitBlock(spend) block=${spendBlock} (gasUsed=${submit2Receipt.gasUsed})`);

  // --- Step 5: THE MEASURED CALL — challengeExitWithSignedSpend, own tx,
  // every storage slot it touches is cold, exactly like the Sepolia tx. ---
  const spendWitness = accumulator.generateWitness(spentTag);
  const challengeHash = await deployerWallet.writeContract({
    address: rootChainAddress,
    abi: rootChainArtifact.abi,
    functionName: 'challengeExitWithSignedSpend',
    args: [
      exitId,
      inputs,
      outputs,
      amounts,
      nonce,
      signature,
      spendBlock,
      { x: BigInt(spendWitness.x), y: BigInt(spendWitness.y) },
    ],
  });
  const challengeReceipt = await publicClient.waitForTransactionReceipt({ hash: challengeHash });

  console.error('');
  console.error('=== RESULT: challengeExitWithSignedSpend, cold storage, standalone tx ===');
  console.log(
    JSON.stringify(
      {
        gasUsed: challengeReceipt.gasUsed.toString(),
        txHash: challengeHash,
        rootChainAddress,
        tokenAddress,
        reactiveMode: true,
        inputCount: inputs.length,
        outputCount: outputs.length,
      },
      null,
      2,
    ),
  );
}

main().catch((err) => {
  console.error(err);
  process.exit(1);
});
