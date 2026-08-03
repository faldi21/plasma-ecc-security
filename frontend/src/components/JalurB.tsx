import { useState, useEffect, useCallback } from 'react'
import { useAccount, useChainId, useSwitchChain, useWalletClient, useWriteContract, useWaitForTransactionReceipt, usePublicClient } from 'wagmi'
import { createPublicClient, http, parseEther, formatEther, type Address, type Hex, keccak256, encodePacked, parseEventLogs } from 'viem'
import { sepolia } from 'wagmi/chains'
import { cn } from '../utils'
import { getNguyenContractConfig, getBackendApiUrl, type NguyenContractConfig } from '../utils/config'
import RootChainUTXONguyenABI from '../abis/RootChainUTXONguyen.json'
import PlasmaChainUTXONguyenABI from '../abis/PlasmaChainUTXONguyen.json'
import PlasmaTokenABI from '../abis/PlasmaToken.json'
import { ArrowDownCircle, Send, PackagePlus, ArrowUpCircle, Loader2, CheckCircle, AlertCircle, Wallet, Network } from 'lucide-react'

const L2_RPC_URL = (import.meta as any).env?.VITE_L2_RPC_URL || 'http://localhost:8645'

const l2Chain = {
  id: 31337,
  name: 'Plasma L2',
  nativeCurrency: { decimals: 18, name: 'Ether', symbol: 'ETH' },
  rpcUrls: { default: { http: [L2_RPC_URL] } },
} as const

const l2PublicClient = createPublicClient({ chain: l2Chain, transport: http(L2_RPC_URL) })

const PREDEFINED_ACCOUNTS = [
  { address: '0x62dc14Fe819A241e176ee6A813f51045d04A0cda', label: 'User A (0x62dc...)' },
  { address: '0xba4BAe28e13cD93396c6A19880d3453E1d0F6c76', label: 'User B (0xba4B...)' },
] as const

interface L1Utxo {
  utxoId: Hex
  amount: bigint
  spent: boolean
  exited: boolean
}

interface PendingExit {
  exitId: Hex
  utxoId: Hex
  amount: bigint
  exitTime: number // unix seconds
}

// Matches RootChainUTXONguyen.EXIT_PERIOD (7 minutes, testing config).
const EXIT_PERIOD_SECONDS = 7 * 60

function SectionCard({ title, icon, accent, children }: { title: string; icon: React.ReactNode; accent: string; children: React.ReactNode }) {
  return (
    <div className="space-y-4 bg-black/40 backdrop-blur-xl p-6 rounded-2xl border border-white/10 shadow-2xl">
      <h3 className={cn('text-lg font-bold flex items-center gap-2', accent)}>
        {icon}
        {title}
      </h3>
      {children}
    </div>
  )
}

export function JalurB() {
  const { address: connectedAddress, isConnected } = useAccount()
  const chainId = useChainId()
  const { switchChain } = useSwitchChain()
  const { data: walletClient } = useWalletClient()
  const l1Client = usePublicClient({ chainId: sepolia.id })

  const [config, setConfig] = useState<NguyenContractConfig | null>(null)
  const [configError, setConfigError] = useState<string | null>(null)

  const [depositAmount, setDepositAmount] = useState('')
  const [transferTo, setTransferTo] = useState<string>(PREDEFINED_ACCOUNTS[0].address)
  const [transferAmount, setTransferAmount] = useState('')
  const [transferStatus, setTransferStatus] = useState<'idle' | 'signing' | 'submitting' | 'success' | 'error'>('idle')
  const [transferError, setTransferError] = useState<string | null>(null)

  const [submitBlockStatus, setSubmitBlockStatus] = useState<'idle' | 'submitting' | 'success' | 'error'>('idle')
  const [submitBlockError, setSubmitBlockError] = useState<string | null>(null)

  const [myUtxos, setMyUtxos] = useState<L1Utxo[]>([])
  const [selectedExitUtxo, setSelectedExitUtxo] = useState<Hex | null>(null)
  const [exitStatus, setExitStatus] = useState<'idle' | 'fetching-witness' | 'submitting' | 'success' | 'error'>('idle')
  const [exitError, setExitError] = useState<string | null>(null)
  const [pendingExits, setPendingExits] = useState<PendingExit[]>([])
  const [finalizeStatus, setFinalizeStatus] = useState<Record<string, 'idle' | 'submitting' | 'success' | 'error'>>({})
  const [now, setNow] = useState(() => Date.now())

  const backendUrl = getBackendApiUrl()

  useEffect(() => {
    getNguyenContractConfig().then(setConfig).catch((e) => setConfigError(e.message))
  }, [])

  // ===== Deposit (direct L1 write, same pattern as DepositForm) =====
  const { data: approveHash, writeContract: writeApprove, isPending: isApprovePending } = useWriteContract()
  const { data: depositHash, writeContract: writeDeposit, isPending: isDepositPending } = useWriteContract()
  const { isSuccess: isApproveConfirmed } = useWaitForTransactionReceipt({ hash: approveHash })
  const { isSuccess: isDepositConfirmed } = useWaitForTransactionReceipt({ hash: depositHash })

  useEffect(() => {
    if (isApproveConfirmed && config && depositAmount) {
      writeDeposit({
        address: config.ROOT_CHAIN_UTXO_NGUYEN_ADDRESS as Address,
        abi: RootChainUTXONguyenABI,
        functionName: 'deposit',
        args: [config.PLASMA_TOKEN_ADDRESS as Address, parseEther(depositAmount)],
        chain: sepolia,
        account: connectedAddress,
      } as any)
    }
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [isApproveConfirmed])

  useEffect(() => {
    if (isDepositConfirmed) setDepositAmount('')
  }, [isDepositConfirmed])

  const handleDeposit = () => {
    if (!config || !depositAmount) return
    writeApprove({
      address: config.PLASMA_TOKEN_ADDRESS as Address,
      abi: PlasmaTokenABI.abi,
      functionName: 'approve',
      args: [config.ROOT_CHAIN_UTXO_NGUYEN_ADDRESS as Address, parseEther(depositAmount)],
      chain: sepolia,
      account: connectedAddress,
    } as any)
  }

  // ===== My L1 UTXOs (exit-eligible: original deposits, not yet spent/exited) =====
  const refreshMyUtxos = useCallback(async () => {
    if (!config || !connectedAddress) return
    const utxoIds = (await l2PublicClient.readContract({
      address: config.ROOT_CHAIN_UTXO_NGUYEN_ADDRESS as Address,
      abi: RootChainUTXONguyenABI,
      functionName: 'getUserUtxos',
      args: [connectedAddress],
    } as any)) as Hex[]

    const utxos: L1Utxo[] = []
    for (const utxoId of utxoIds) {
      const utxo = (await l2PublicClient.readContract({
        address: config.ROOT_CHAIN_UTXO_NGUYEN_ADDRESS as Address,
        abi: RootChainUTXONguyenABI,
        functionName: 'getUtxo',
        args: [utxoId],
      } as any)) as any
      utxos.push({ utxoId, amount: utxo.amount, spent: utxo.spent, exited: utxo.exited })
    }
    setMyUtxos(utxos)
  }, [config, connectedAddress])

  useEffect(() => {
    refreshMyUtxos()
    const interval = setInterval(refreshMyUtxos, 5000)
    return () => clearInterval(interval)
  }, [refreshMyUtxos])

  // ===== Transfer (operator-relayed via backend, signed by the user) =====
  const handleTransfer = async () => {
    if (!config || !connectedAddress || !walletClient || !transferAmount || !transferTo) return
    setTransferStatus('signing')
    setTransferError(null)
    try {
      const amount = parseEther(transferAmount)
      const token = config.PLASMA_TOKEN_ADDRESS as Address

      const userUtxoIds = (await l2PublicClient.readContract({
        address: config.PLASMA_CHAIN_UTXO_NGUYEN_ADDRESS as Address,
        abi: PlasmaChainUTXONguyenABI,
        functionName: 'getUserUtxos',
        args: [connectedAddress],
      } as any)) as Hex[]

      const inputUtxoIds: Hex[] = []
      let totalInput = 0n
      for (const utxoId of userUtxoIds) {
        if (totalInput >= amount) break
        const utxo = (await l2PublicClient.readContract({
          address: config.PLASMA_CHAIN_UTXO_NGUYEN_ADDRESS as Address,
          abi: PlasmaChainUTXONguyenABI,
          functionName: 'utxos',
          args: [utxoId],
        } as any)) as [Hex, Address, Address, bigint, bigint, boolean, Hex]
        const [, , utxoToken, utxoAmount, , spent] = utxo
        if (!spent && utxoToken.toLowerCase() === token.toLowerCase()) {
          inputUtxoIds.push(utxoId)
          totalInput += utxoAmount
        }
      }

      if (totalInput < amount) {
        throw new Error(`Insufficient L2 balance. Have: ${formatEther(totalInput)}, Need: ${formatEther(amount)}`)
      }

      const change = totalInput - amount
      const outputOwners: Address[] = [transferTo as Address]
      const outputAmounts: bigint[] = [amount]
      if (change > 0n) {
        outputOwners.push(connectedAddress)
        outputAmounts.push(change)
      }

      const nonce = (await l2PublicClient.readContract({
        address: config.PLASMA_CHAIN_UTXO_NGUYEN_ADDRESS as Address,
        abi: PlasmaChainUTXONguyenABI,
        functionName: 'nonces',
        args: [connectedAddress],
      } as any)) as bigint

      const messageHash = keccak256(
        encodePacked(['bytes32[]', 'address[]', 'uint256[]', 'uint256'], [inputUtxoIds, outputOwners, outputAmounts, nonce])
      )
      const signature = await walletClient.signMessage({ message: { raw: messageHash } })

      setTransferStatus('submitting')
      const res = await fetch(`${backendUrl}/api/nguyen/transfer`, {
        method: 'POST',
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify({ from: connectedAddress, to: transferTo, token, amount: amount.toString(), signature }),
      })
      const data = await res.json()
      if (!data.success) throw new Error(data.error || 'Transfer failed')

      setTransferStatus('success')
      setTransferAmount('')
    } catch (err: any) {
      setTransferError(err.message || 'Transfer failed')
      setTransferStatus('error')
    }
  }

  // ===== Submit block (manual, per approved plan — no auto-timer) =====
  const handleSubmitBlock = async () => {
    setSubmitBlockStatus('submitting')
    setSubmitBlockError(null)
    try {
      const res = await fetch(`${backendUrl}/api/nguyen/submit-block`, { method: 'POST' })
      const data = await res.json()
      if (!data.success) throw new Error(data.error || 'Submit block failed')
      setSubmitBlockStatus('success')
      refreshMyUtxos()
    } catch (err: any) {
      setSubmitBlockError(err.message || 'Submit block failed')
      setSubmitBlockStatus('error')
    }
  }

  // ===== Withdraw (exit an original, un-transferred deposit UTXO) =====
  const handleExit = async () => {
    if (!config || !connectedAddress || !walletClient || !selectedExitUtxo || !l1Client) return
    setExitStatus('fetching-witness')
    setExitError(null)
    try {
      const res = await fetch(`${backendUrl}/api/nguyen/witness/${selectedExitUtxo}`)
      const data = await res.json()
      if (!data.success) throw new Error(data.error || 'Failed to get witness')

      const exitAmount = myUtxos.find((u) => u.utxoId === selectedExitUtxo)?.amount ?? 0n

      setExitStatus('submitting')
      const hash = await walletClient.writeContract({
        address: config.ROOT_CHAIN_UTXO_NGUYEN_ADDRESS as Address,
        abi: RootChainUTXONguyenABI,
        functionName: 'startExit',
        args: [selectedExitUtxo, BigInt(data.blockNumber), { x: BigInt(data.witness.x), y: BigInt(data.witness.y) }],
        chain: sepolia,
        account: connectedAddress,
      } as any)

      const receipt = await l1Client.waitForTransactionReceipt({ hash })
      const logs = parseEventLogs({ abi: RootChainUTXONguyenABI, logs: receipt.logs, eventName: 'ExitStarted' })
      if (logs.length === 0) throw new Error('startExit did not emit ExitStarted')

      const exitId = (logs[0] as any).args.exitId as Hex
      const block = await l1Client.getBlock({ blockHash: receipt.blockHash })
      const exitTime = Number(block.timestamp) + EXIT_PERIOD_SECONDS

      setPendingExits((prev) => [...prev, { exitId, utxoId: selectedExitUtxo, amount: exitAmount, exitTime }])
      setExitStatus('success')
      refreshMyUtxos()
    } catch (err: any) {
      setExitError(err.message || 'Exit failed')
      setExitStatus('error')
    }
  }

  // Tick every second so the finalize countdown updates.
  useEffect(() => {
    const interval = setInterval(() => setNow(Date.now()), 1000)
    return () => clearInterval(interval)
  }, [])

  const handleFinalize = async (exitId: Hex) => {
    if (!config || !connectedAddress || !walletClient) return
    setFinalizeStatus((prev) => ({ ...prev, [exitId]: 'submitting' }))
    try {
      const hash = await walletClient.writeContract({
        address: config.ROOT_CHAIN_UTXO_NGUYEN_ADDRESS as Address,
        abi: RootChainUTXONguyenABI,
        functionName: 'finalizeExit',
        args: [exitId],
        chain: sepolia,
        account: connectedAddress,
      } as any)
      await l1Client?.waitForTransactionReceipt({ hash })
      setFinalizeStatus((prev) => ({ ...prev, [exitId]: 'success' }))
      setPendingExits((prev) => prev.filter((e) => e.exitId !== exitId))
    } catch {
      setFinalizeStatus((prev) => ({ ...prev, [exitId]: 'error' }))
    }
  }

  if (!isConnected) {
    return (
      <div className="flex flex-col items-center justify-center p-12 text-center space-y-4 bg-white/5 rounded-xl border border-white/10">
        <Wallet className="w-12 h-12 text-gray-500" />
        <h3 className="text-xl font-semibold">Wallet Not Connected</h3>
        <p className="text-gray-400">Connect your wallet to use Jalur B (pairing accumulator).</p>
      </div>
    )
  }

  if (configError) {
    return (
      <div className="flex flex-col items-center justify-center p-12 text-center space-y-4 bg-white/5 rounded-xl border border-white/10">
        <AlertCircle className="w-12 h-12 text-red-500" />
        <h3 className="text-xl font-semibold">Jalur B Not Available</h3>
        <p className="text-gray-400 max-w-md">{configError}</p>
      </div>
    )
  }

  if (!config) {
    return (
      <div className="flex flex-col items-center justify-center p-12 text-center space-y-4 bg-white/5 rounded-xl border border-white/10">
        <Loader2 className="w-12 h-12 text-gray-500 animate-spin" />
        <h3 className="text-xl font-semibold">Loading Configuration</h3>
      </div>
    )
  }

  const exitEligibleUtxos = myUtxos.filter((u) => !u.spent && !u.exited)

  return (
    <div className="w-full max-w-2xl mx-auto space-y-6">
      <div className="p-4 rounded-xl bg-purple-500/10 border border-purple-500/20 text-sm text-purple-300">
        Jalur B — pairing (Nguyen) accumulator. Minimal demo: deposit → transfer → submit block → withdraw.
        Only your own un-transferred deposits can currently be withdrawn here (see plan notes).
      </div>

      <SectionCard title="Deposit" icon={<ArrowDownCircle className="w-5 h-5" />} accent="text-blue-400">
        {chainId !== sepolia.id ? (
          <button onClick={() => switchChain({ chainId: sepolia.id })} className="w-full py-2.5 rounded-lg bg-yellow-500/20 border border-yellow-500/50 text-yellow-500 font-medium flex items-center justify-center gap-2">
            <Network className="w-4 h-4" /> Switch to Sepolia
          </button>
        ) : (
          <div className="flex gap-2">
            <input
              type="number"
              placeholder="0.00"
              className="flex-1 p-2.5 rounded-lg bg-black/50 border border-white/10 font-mono"
              value={depositAmount}
              onChange={(e) => setDepositAmount(e.target.value)}
            />
            <button
              onClick={handleDeposit}
              disabled={!depositAmount || isApprovePending || isDepositPending}
              className="px-4 py-2.5 rounded-lg bg-blue-600 text-white font-medium disabled:opacity-50 flex items-center gap-2"
            >
              {(isApprovePending || isDepositPending) && <Loader2 className="w-4 h-4 animate-spin" />}
              Deposit
            </button>
          </div>
        )}
      </SectionCard>

      <SectionCard title="Transfer (L2)" icon={<Send className="w-5 h-5" />} accent="text-green-400">
        <div className="space-y-2">
          <select
            className="w-full p-2.5 rounded-lg bg-black/50 border border-white/10 text-sm"
            value={transferTo}
            onChange={(e) => setTransferTo(e.target.value)}
          >
            {PREDEFINED_ACCOUNTS.map((acc) => (
              <option key={acc.address} value={acc.address}>{acc.label}</option>
            ))}
          </select>
          <div className="flex gap-2">
            <input
              type="number"
              placeholder="0.00"
              className="flex-1 p-2.5 rounded-lg bg-black/50 border border-white/10 font-mono"
              value={transferAmount}
              onChange={(e) => setTransferAmount(e.target.value)}
            />
            <button
              onClick={handleTransfer}
              disabled={!transferAmount || transferStatus === 'signing' || transferStatus === 'submitting'}
              className="px-4 py-2.5 rounded-lg bg-green-600 text-white font-medium disabled:opacity-50 flex items-center gap-2"
            >
              {(transferStatus === 'signing' || transferStatus === 'submitting') && <Loader2 className="w-4 h-4 animate-spin" />}
              Send
            </button>
          </div>
          {transferStatus === 'success' && <p className="text-xs text-green-400 flex items-center gap-1"><CheckCircle className="w-3 h-3" /> Transfer submitted.</p>}
          {transferStatus === 'error' && <p className="text-xs text-red-400 flex items-center gap-1"><AlertCircle className="w-3 h-3" /> {transferError}</p>}
        </div>
      </SectionCard>

      <SectionCard title="Submit Block (operator)" icon={<PackagePlus className="w-5 h-5" />} accent="text-cyan-400">
        <button
          onClick={handleSubmitBlock}
          disabled={submitBlockStatus === 'submitting'}
          className="w-full py-2.5 rounded-lg bg-cyan-600 text-white font-medium disabled:opacity-50 flex items-center justify-center gap-2"
        >
          {submitBlockStatus === 'submitting' && <Loader2 className="w-4 h-4 animate-spin" />}
          Submit Block
        </button>
        {submitBlockStatus === 'success' && <p className="text-xs text-green-400 mt-2 flex items-center gap-1"><CheckCircle className="w-3 h-3" /> Block submitted.</p>}
        {submitBlockStatus === 'error' && <p className="text-xs text-red-400 mt-2 flex items-center gap-1"><AlertCircle className="w-3 h-3" /> {submitBlockError}</p>}
      </SectionCard>

      <SectionCard title="Withdraw" icon={<ArrowUpCircle className="w-5 h-5" />} accent="text-orange-400">
        {exitEligibleUtxos.length === 0 ? (
          <p className="text-sm text-gray-400">No exit-eligible UTXOs (deposit first, and make sure a block has been submitted).</p>
        ) : (
          <div className="space-y-2">
            <select
              className="w-full p-2.5 rounded-lg bg-black/50 border border-white/10 text-sm font-mono"
              value={selectedExitUtxo ?? ''}
              onChange={(e) => setSelectedExitUtxo(e.target.value as Hex)}
            >
              <option value="" disabled>Select a UTXO...</option>
              {exitEligibleUtxos.map((u) => (
                <option key={u.utxoId} value={u.utxoId}>
                  {u.utxoId.slice(0, 12)}... — {formatEther(u.amount)} PLASMA
                </option>
              ))}
            </select>
            <button
              onClick={handleExit}
              disabled={!selectedExitUtxo || exitStatus === 'fetching-witness' || exitStatus === 'submitting'}
              className="w-full py-2.5 rounded-lg bg-orange-600 text-white font-medium disabled:opacity-50 flex items-center justify-center gap-2"
            >
              {(exitStatus === 'fetching-witness' || exitStatus === 'submitting') && <Loader2 className="w-4 h-4 animate-spin" />}
              Start Exit
            </button>
            {exitStatus === 'success' && <p className="text-xs text-green-400 flex items-center gap-1"><CheckCircle className="w-3 h-3" /> Exit started (7 min challenge period).</p>}
            {exitStatus === 'error' && <p className="text-xs text-red-400 flex items-center gap-1"><AlertCircle className="w-3 h-3" /> {exitError}</p>}
          </div>
        )}

        {pendingExits.length > 0 && (
          <div className="space-y-2 pt-2 border-t border-white/10">
            <p className="text-xs font-medium text-gray-500 uppercase tracking-wider">Pending Exits</p>
            {pendingExits.map((exit) => {
              const secondsLeft = Math.max(0, exit.exitTime - Math.floor(now / 1000))
              const ready = secondsLeft === 0
              const status = finalizeStatus[exit.exitId] ?? 'idle'
              return (
                <div key={exit.exitId} className="p-3 rounded-lg bg-white/5 border border-white/10 flex items-center justify-between gap-3">
                  <div className="text-xs font-mono text-gray-300">
                    {exit.utxoId.slice(0, 10)}... — {formatEther(exit.amount)} PLASMA
                  </div>
                  <button
                    onClick={() => handleFinalize(exit.exitId)}
                    disabled={!ready || status === 'submitting' || status === 'success'}
                    className="px-3 py-1.5 rounded-lg bg-orange-600 text-white text-xs font-medium disabled:opacity-50 flex items-center gap-1.5 shrink-0"
                  >
                    {status === 'submitting' && <Loader2 className="w-3 h-3 animate-spin" />}
                    {ready ? 'Finalize' : `${secondsLeft}s`}
                  </button>
                </div>
              )
            })}
          </div>
        )}
      </SectionCard>
    </div>
  )
}
