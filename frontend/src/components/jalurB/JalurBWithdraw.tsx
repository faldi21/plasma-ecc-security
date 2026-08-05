import { useState, useEffect, useCallback, useRef } from 'react'
import { useAccount, useChainId, useSwitchChain, useWalletClient, usePublicClient } from 'wagmi'
import { parseEther, formatEther, type Address, type Hex, parseEventLogs, type AbiEvent } from 'viem'
import { sepolia } from 'wagmi/chains'
import { cn } from '../../utils'
import { getNguyenContractConfig, getBackendApiUrl, type NguyenContractConfig } from '../../utils/config'
import RootChainUTXONguyenABI from '../../abis/RootChainUTXONguyen.json'
import PlasmaChainUTXONguyenABI from '../../abis/PlasmaChainUTXONguyen.json'
import { ArrowUpCircle, Loader2, CheckCircle, AlertCircle, Wallet, Network, Clock, Coins, ExternalLink } from 'lucide-react'
import { EXIT_PERIOD_SECONDS, l2PublicClient, relaySignedTransfer } from './shared'

const HISTORY_STORAGE_KEY = 'plasma-utxo-nguyen-withdraw-history'
const AUTO_FINALIZE_KEY = 'plasma-utxo-nguyen-auto-finalize'
const ZERO_ADDRESS = '0x0000000000000000000000000000000000000000'

const exitStartedEvent = (RootChainUTXONguyenABI as any[]).find((e) => e.type === 'event' && e.name === 'ExitStarted') as AbiEvent

interface WithdrawalHistoryItem {
  exitId: Hex
  utxoId: Hex
  amount: string
  l1TxHash?: string
  createdAt: number
}

interface ExitStatus {
  exitTime: number
  processed: boolean
  challenged: boolean
}

function loadHistory(): WithdrawalHistoryItem[] {
  if (typeof window === 'undefined') return []
  try {
    const raw = window.localStorage.getItem(HISTORY_STORAGE_KEY)
    return raw ? (JSON.parse(raw) as WithdrawalHistoryItem[]) : []
  } catch {
    return []
  }
}

// Poll the witness endpoint until the consolidated UTXO has been committed
// into a submitted block (the auto-submit timer fires ~10s after a pending
// transfer — see PlasmaServiceUTXONguyen.BLOCK_CONFIG_NGUYEN).
async function pollForWitness(
  backendUrl: string,
  utxoId: Hex,
  { intervalMs = 2000, timeoutMs = 90000 } = {}
): Promise<{ witness: { x: string; y: string }; blockNumber: string }> {
  const deadline = Date.now() + timeoutMs
  while (Date.now() < deadline) {
    const res = await fetch(`${backendUrl}/api/nguyen/witness/${utxoId}`)
    const data = await res.json()
    if (data.success) return { witness: data.witness, blockNumber: data.blockNumber }
    await new Promise((resolve) => setTimeout(resolve, intervalMs))
  }
  throw new Error('Timed out waiting for the consolidation UTXO to be committed in a block')
}

export function JalurBWithdraw() {
  const { address: connectedAddress, isConnected } = useAccount()
  const chainId = useChainId()
  const { switchChain } = useSwitchChain()
  const { data: walletClient } = useWalletClient()
  const l1Client = usePublicClient({ chainId: sepolia.id })

  const [config, setConfig] = useState<NguyenContractConfig | null>(null)
  const [configError, setConfigError] = useState<string | null>(null)

  const [l2Balance, setL2Balance] = useState(0n)
  const [isLoadingBalance, setIsLoadingBalance] = useState(false)

  const [withdrawAmount, setWithdrawAmount] = useState('')
  const [withdrawStep, setWithdrawStep] = useState<'idle' | 'consolidating' | 'waiting-block' | 'submitting' | 'success' | 'error'>('idle')
  const [withdrawError, setWithdrawError] = useState<string | null>(null)

  const [history, setHistory] = useState<WithdrawalHistoryItem[]>(loadHistory)
  const [exitStatuses, setExitStatuses] = useState<Record<string, ExitStatus>>({})
  const [finalizingId, setFinalizingId] = useState<Hex | null>(null)
  const [finalizeError, setFinalizeError] = useState<string | null>(null)
  const [autoFinalizeEnabled, setAutoFinalizeEnabled] = useState(true)
  const autoFinalizeAttempted = useRef<Record<string, boolean>>({})
  const [now, setNow] = useState(() => Math.floor(Date.now() / 1000))
  const [reconciling, setReconciling] = useState(false)

  const backendUrl = getBackendApiUrl()

  useEffect(() => {
    getNguyenContractConfig().then(setConfig).catch((e) => setConfigError(e.message))
  }, [])

  const fetchL2Balance = useCallback(async () => {
    if (!config || !connectedAddress) return
    setIsLoadingBalance(true)
    try {
      const balance = (await l2PublicClient.readContract({
        address: config.PLASMA_CHAIN_UTXO_NGUYEN_ADDRESS as Address,
        abi: PlasmaChainUTXONguyenABI,
        functionName: 'getUserBalance',
        args: [connectedAddress, config.PLASMA_TOKEN_ADDRESS as Address],
      } as any)) as bigint
      setL2Balance(balance)
    } catch (e) {
      console.error('Failed to fetch Jalur B L2 balance:', e)
    } finally {
      setIsLoadingBalance(false)
    }
  }, [config, connectedAddress])

  useEffect(() => {
    fetchL2Balance()
    const interval = setInterval(fetchL2Balance, 5000)
    return () => clearInterval(interval)
  }, [fetchL2Balance])

  useEffect(() => {
    if (typeof window === 'undefined') return
    const saved = window.localStorage.getItem(AUTO_FINALIZE_KEY)
    if (saved !== null) setAutoFinalizeEnabled(saved === 'true')
  }, [])

  useEffect(() => {
    if (typeof window === 'undefined') return
    window.localStorage.setItem(AUTO_FINALIZE_KEY, String(autoFinalizeEnabled))
  }, [autoFinalizeEnabled])

  useEffect(() => {
    if (typeof window === 'undefined') return
    try {
      window.localStorage.setItem(HISTORY_STORAGE_KEY, JSON.stringify(history))
    } catch (e) {
      console.warn('Failed to persist Jalur B withdraw history:', e)
    }
  }, [history])

  const addHistoryItems = useCallback((items: WithdrawalHistoryItem[]) => {
    if (items.length === 0) return
    setHistory((prev) => {
      const seen = new Set(prev.map((p) => p.exitId.toLowerCase()))
      const next = [...prev]
      for (const item of items) {
        if (seen.has(item.exitId.toLowerCase())) continue
        seen.add(item.exitId.toLowerCase())
        next.push(item)
      }
      return next.sort((a, b) => b.createdAt - a.createdAt).slice(0, 50)
    })
  }, [])

  // Reconstruct history from on-chain ExitStarted events for this address.
  // This is what makes "already-started but never finalized" exits recoverable
  // even if they predate this browser's localStorage or the tab was closed
  // before the exit was recorded locally.
  const reconcileFromChain = useCallback(async () => {
    if (!l1Client || !config || !connectedAddress) return
    setReconciling(true)
    try {
      const latest = await l1Client.getBlockNumber()
      const chunk = 10_000n
      const maxChunks = 12 // ~120k blocks back (~2-3 weeks on Sepolia)
      let toBlock = latest
      const found: WithdrawalHistoryItem[] = []

      for (let i = 0; i < maxChunks && toBlock > 0n; i++) {
        const fromBlock = toBlock > chunk ? toBlock - chunk + 1n : 0n
        try {
          const logs = await l1Client.getLogs({
            address: config.ROOT_CHAIN_UTXO_NGUYEN_ADDRESS as Address,
            event: exitStartedEvent,
            args: { user: connectedAddress },
            fromBlock,
            toBlock,
          })
          for (const log of logs) {
            const args = (log as any).args
            found.push({
              exitId: args.exitId,
              utxoId: args.utxoId,
              amount: formatEther(args.amount as bigint),
              l1TxHash: log.transactionHash ?? undefined,
              createdAt: Date.now(),
            })
          }
        } catch (e) {
          console.warn('getLogs chunk failed, stopping backward scan:', e)
          break
        }
        if (fromBlock === 0n) break
        toBlock = fromBlock - 1n
      }

      addHistoryItems(found)
    } catch (e) {
      console.warn('Failed to reconcile Jalur B exits from chain:', e)
    } finally {
      setReconciling(false)
    }
  }, [l1Client, config, connectedAddress, addHistoryItems])

  useEffect(() => {
    reconcileFromChain()
  }, [reconcileFromChain])

  // Poll authoritative on-chain status for every known exit.
  useEffect(() => {
    if (!l1Client || !config || history.length === 0) return
    let cancelled = false

    const fetchStatuses = async () => {
      const updates: Record<string, ExitStatus> = {}
      await Promise.all(
        history.map(async (item) => {
          try {
            const exitData = (await l1Client.readContract({
              address: config.ROOT_CHAIN_UTXO_NGUYEN_ADDRESS as Address,
              abi: RootChainUTXONguyenABI,
              functionName: 'exits',
              args: [item.exitId],
            } as any)) as [Address, Hex, Address, bigint, bigint, bigint, boolean, boolean]
            const [owner, , , , , exitTime, processed, challenged] = exitData
            if (owner.toLowerCase() === ZERO_ADDRESS) return
            updates[item.exitId] = { exitTime: Number(exitTime), processed, challenged }
          } catch (e) {
            console.warn(`Failed to fetch exit ${item.exitId}:`, e)
          }
        })
      )
      if (!cancelled && Object.keys(updates).length > 0) {
        setExitStatuses((prev) => ({ ...prev, ...updates }))
      }
    }

    fetchStatuses()
    const interval = setInterval(fetchStatuses, 10000)
    return () => {
      cancelled = true
      clearInterval(interval)
    }
  }, [history, l1Client, config])

  useEffect(() => {
    const interval = setInterval(() => setNow(Math.floor(Date.now() / 1000)), 1000)
    return () => clearInterval(interval)
  }, [])

  // Withdraw by amount: consolidate L2 UTXOs into one exact-amount UTXO via a
  // self-transfer (to === connectedAddress), wait for it to be committed in a
  // block, then exit that UTXO. Reuses the same signed-transfer path as a
  // normal send — see relaySignedTransfer in shared.ts.
  const handleWithdraw = async () => {
    if (!config || !connectedAddress || !walletClient || !l1Client || !withdrawAmount) return
    setWithdrawError(null)
    try {
      const amount = parseEther(withdrawAmount)

      setWithdrawStep('consolidating')
      const { outputUtxoIds } = await relaySignedTransfer({
        config,
        connectedAddress,
        walletClient,
        to: connectedAddress,
        amount,
        backendUrl,
      })
      const exitUtxoId = outputUtxoIds[0]
      if (!exitUtxoId) throw new Error('Consolidation did not produce an output UTXO')

      setWithdrawStep('waiting-block')
      const { witness, blockNumber } = await pollForWitness(backendUrl, exitUtxoId)

      setWithdrawStep('submitting')
      const hash = await walletClient.writeContract({
        address: config.ROOT_CHAIN_UTXO_NGUYEN_ADDRESS as Address,
        abi: RootChainUTXONguyenABI,
        functionName: 'startExit',
        args: [exitUtxoId, BigInt(blockNumber), { x: BigInt(witness.x), y: BigInt(witness.y) }],
        chain: sepolia,
        account: connectedAddress,
      } as any)

      const receipt = await l1Client.waitForTransactionReceipt({ hash })
      const logs = parseEventLogs({ abi: RootChainUTXONguyenABI, logs: receipt.logs, eventName: 'ExitStarted' })
      if (logs.length === 0) throw new Error('startExit did not emit ExitStarted')

      const exitId = (logs[0] as any).args.exitId as Hex
      addHistoryItems([{ exitId, utxoId: exitUtxoId, amount: withdrawAmount, l1TxHash: hash, createdAt: Date.now() }])

      setWithdrawStep('success')
      setWithdrawAmount('')
      fetchL2Balance()
    } catch (err: any) {
      setWithdrawError(err.message || 'Withdrawal failed')
      setWithdrawStep('error')
    }
  }

  const handleFinalize = useCallback(
    async (exitId: Hex) => {
      if (!config || !connectedAddress || !walletClient || !l1Client) return
      setFinalizingId(exitId)
      setFinalizeError(null)
      try {
        if (chainId !== sepolia.id) {
          await switchChain({ chainId: sepolia.id })
          await new Promise((resolve) => setTimeout(resolve, 2000))
        }
        const hash = await walletClient.writeContract({
          address: config.ROOT_CHAIN_UTXO_NGUYEN_ADDRESS as Address,
          abi: RootChainUTXONguyenABI,
          functionName: 'finalizeExit',
          args: [exitId],
          chain: sepolia,
          account: connectedAddress,
        } as any)
        await l1Client.waitForTransactionReceipt({ hash })
        setExitStatuses((prev) => ({ ...prev, [exitId]: { ...(prev[exitId] ?? { exitTime: 0, challenged: false }), processed: true } }))
      } catch (err: any) {
        setFinalizeError(err.message || 'Finalize failed')
      } finally {
        setFinalizingId(null)
      }
    },
    [config, connectedAddress, walletClient, l1Client, chainId, switchChain]
  )

  // Auto-finalize whichever pending exit becomes ready, once each.
  useEffect(() => {
    if (!autoFinalizeEnabled || finalizingId || !walletClient || !config) return
    const readyItem = history.find((item) => {
      const status = exitStatuses[item.exitId]
      if (!status || status.processed || status.challenged) return false
      return now >= status.exitTime
    })
    if (!readyItem) return
    if (autoFinalizeAttempted.current[readyItem.exitId]) return
    autoFinalizeAttempted.current[readyItem.exitId] = true
    handleFinalize(readyItem.exitId)
  }, [autoFinalizeEnabled, finalizingId, walletClient, config, history, exitStatuses, now, handleFinalize])

  if (!isConnected) {
    return (
      <div className="flex flex-col items-center justify-center p-12 text-center space-y-4 bg-white/5 rounded-xl border border-white/10">
        <Wallet className="w-12 h-12 text-gray-500" />
        <h3 className="text-xl font-semibold">Wallet Not Connected</h3>
        <p className="text-gray-400">Connect your wallet to withdraw from Jalur B.</p>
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

  const isProcessing = withdrawStep === 'consolidating' || withdrawStep === 'waiting-block' || withdrawStep === 'submitting'
  const amountBigInt = withdrawAmount ? parseEther(withdrawAmount) : 0n
  const isInsufficientBalance = amountBigInt > l2Balance && withdrawAmount !== ''
  const maxBalance = formatEther(l2Balance)

  const formatTimeRemaining = (exitTime?: number) => {
    if (!exitTime) return 'Unknown'
    const remaining = exitTime - now
    if (remaining <= 0) return 'Ready to finalize'
    const minutes = Math.floor(remaining / 60)
    const seconds = remaining % 60
    return `${minutes}m ${seconds}s remaining`
  }

  return (
    <div className="w-full max-w-md mx-auto space-y-6">
      <div className="space-y-6 bg-black/40 backdrop-blur-xl p-8 rounded-2xl border border-white/10 shadow-2xl">
        <div className="space-y-2">
          <h3 className="text-xl font-bold bg-gradient-to-r from-orange-400 to-red-500 bg-clip-text text-transparent flex items-center gap-2">
            <ArrowUpCircle className="w-5 h-5 text-orange-400" />
            Withdraw to L1 (Jalur B)
          </h3>
          <p className="text-sm text-gray-400">Enter an amount to exit from your L2 balance. UTXOs are consolidated automatically behind the scenes.</p>
        </div>

        <div className="p-3 rounded-lg bg-white/5 border border-white/10 flex justify-between items-center">
          <div className="flex items-center gap-2">
            <Coins className="w-4 h-4 text-yellow-500" />
            <span className="text-sm text-gray-400">L2 Balance:</span>
          </div>
          <div className="flex items-center gap-2">
            {isLoadingBalance ? <Loader2 className="w-4 h-4 animate-spin text-gray-500" /> : <span className="font-mono font-medium text-orange-400">{maxBalance} PLASMA</span>}
          </div>
        </div>

        <div className="space-y-2">
          <div className="flex justify-between items-center">
            <label className="text-xs font-medium text-gray-500 uppercase tracking-wider">Amount</label>
            <span className="text-xs text-gray-400">Available: {maxBalance} PLASMA</span>
          </div>
          <div className="relative">
            <input
              type="number"
              step="0.0001"
              placeholder="0.00"
              className={cn(
                'w-full p-3 pr-20 rounded-lg bg-black/50 border text-lg font-mono focus:outline-none transition-colors',
                isInsufficientBalance ? 'border-red-500/50 focus:border-red-500' : 'border-white/10 focus:border-orange-500/50'
              )}
              value={withdrawAmount}
              onChange={(e) => setWithdrawAmount(e.target.value)}
              disabled={isProcessing}
            />
            <div className="absolute right-3 top-1/2 -translate-y-1/2 flex items-center gap-2">
              <button
                type="button"
                onClick={() => setWithdrawAmount(maxBalance)}
                className="text-xs font-medium text-orange-400 hover:text-orange-300 transition-colors px-2 py-1 rounded hover:bg-orange-500/10"
                disabled={isProcessing}
              >
                MAX
              </button>
              <span className="text-sm font-medium text-gray-500">PLASMA</span>
            </div>
          </div>
          {isInsufficientBalance && (
            <p className="text-xs text-red-400 flex items-center gap-1">
              <AlertCircle className="w-3 h-3" />
              Insufficient balance. Maximum: {maxBalance} PLASMA
            </p>
          )}
        </div>

        {withdrawError && (
          <div className="p-3 rounded-lg bg-red-500/10 border border-red-500/20 text-red-400 text-sm flex items-start gap-2">
            <AlertCircle className="w-4 h-4 mt-0.5 shrink-0" />
            <span>{withdrawError}</span>
          </div>
        )}

        {withdrawStep === 'consolidating' && (
          <div className="p-3 rounded-lg bg-blue-500/10 border border-blue-500/20 text-blue-400 text-sm flex items-center gap-2">
            <Loader2 className="w-4 h-4 animate-spin" />
            <span>Consolidating L2 UTXOs (one L1 confirmation)...</span>
          </div>
        )}
        {withdrawStep === 'waiting-block' && (
          <div className="p-3 rounded-lg bg-blue-500/10 border border-blue-500/20 text-blue-400 text-sm flex items-center gap-2">
            <Loader2 className="w-4 h-4 animate-spin" />
            <span>Waiting for the block to be auto-submitted (~10s)...</span>
          </div>
        )}
        {withdrawStep === 'submitting' && (
          <div className="p-3 rounded-lg bg-purple-500/10 border border-purple-500/20 text-purple-400 text-sm flex items-center gap-2">
            <Loader2 className="w-4 h-4 animate-spin" />
            <span>Confirm the exit transaction in your wallet...</span>
          </div>
        )}
        {withdrawStep === 'success' && (
          <p className="text-xs text-green-400 flex items-center gap-1">
            <CheckCircle className="w-3 h-3" /> Exit started ({Math.round(EXIT_PERIOD_SECONDS / 60)} min challenge period).
          </p>
        )}

        {chainId !== sepolia.id ? (
          <button
            onClick={() => switchChain({ chainId: sepolia.id })}
            className="w-full py-3 rounded-lg bg-yellow-500/20 border border-yellow-500/50 text-yellow-500 font-medium hover:bg-yellow-500/30 transition-all flex items-center justify-center gap-2"
          >
            <Network className="w-4 h-4" />
            Switch to Sepolia
          </button>
        ) : (
          <button
            onClick={handleWithdraw}
            disabled={!withdrawAmount || isInsufficientBalance || l2Balance === 0n || isProcessing}
            className="w-full py-3 rounded-lg bg-gradient-to-r from-orange-500 to-red-600 text-white font-medium hover:opacity-90 disabled:opacity-50 disabled:cursor-not-allowed transition-all shadow-lg shadow-orange-500/20 flex items-center justify-center gap-2"
          >
            {isProcessing && <Loader2 className="w-4 h-4 animate-spin" />}
            {isProcessing ? 'Processing...' : 'Start Withdrawal'}
          </button>
        )}
      </div>

      <div className="space-y-6 bg-black/40 backdrop-blur-xl p-8 rounded-2xl border border-white/10 shadow-2xl">
        <div className="flex items-center justify-between">
          <div className="space-y-1">
            <h3 className="text-lg font-semibold text-white flex items-center gap-2">
              <Clock className="w-5 h-5 text-yellow-400" />
              Exit History
            </h3>
            <p className="text-sm text-gray-400">
              Loaded from this browser and reconciled against on-chain exits{reconciling && <span className="text-fuchsia-400"> (syncing...)</span>}.
            </p>
          </div>
          <button
            type="button"
            onClick={reconcileFromChain}
            className="px-3 py-1.5 rounded-lg text-xs font-medium bg-white/5 text-gray-400 hover:bg-white/10 border border-white/10 transition-all"
          >
            Resync
          </button>
        </div>

        <label className="flex items-center gap-3 text-xs text-gray-400">
          <input
            type="checkbox"
            className="h-4 w-4 rounded border-white/20 bg-black/40 text-green-500 focus:ring-green-500/40"
            checked={autoFinalizeEnabled}
            onChange={(e) => setAutoFinalizeEnabled(e.target.checked)}
          />
          Auto finalize when ready (wallet confirmation required)
        </label>

        {finalizeError && (
          <div className="p-3 rounded-lg bg-red-500/10 border border-red-500/20 text-red-400 text-sm flex items-start gap-2">
            <AlertCircle className="w-4 h-4 mt-0.5 shrink-0" />
            <span>{finalizeError}</span>
          </div>
        )}

        {history.length === 0 ? (
          <div className="text-sm text-gray-500">No exits started yet.</div>
        ) : (
          <div className="space-y-3">
            {history.map((item) => {
              const status = exitStatuses[item.exitId]
              const isReady = status ? now >= status.exitTime : false
              const label = status?.challenged ? 'Challenged' : status?.processed ? 'Finalized' : isReady ? 'Ready' : 'Waiting'
              return (
                <div key={item.exitId} className="p-4 rounded-lg bg-white/5 border border-white/10 flex flex-col gap-3">
                  <div className="flex items-start justify-between gap-4">
                    <div className="space-y-1">
                      <div className="font-mono text-xs text-gray-300">
                        Exit: {item.exitId.slice(0, 10)}...{item.exitId.slice(-8)}
                      </div>
                      <div className="text-xs text-gray-500">Amount: {item.amount} PLASMA</div>
                      <div className="text-xs text-gray-500">Challenge: {formatTimeRemaining(status?.exitTime)}</div>
                    </div>
                    <div
                      className={cn(
                        'text-xs font-medium px-2 py-1 rounded-full border shrink-0',
                        label === 'Ready'
                          ? 'text-green-400 border-green-500/40 bg-green-500/10'
                          : label === 'Finalized'
                            ? 'text-blue-400 border-blue-500/40 bg-blue-500/10'
                            : label === 'Challenged'
                              ? 'text-red-400 border-red-500/40 bg-red-500/10'
                              : 'text-yellow-400 border-yellow-500/40 bg-yellow-500/10'
                      )}
                    >
                      {label}
                    </div>
                  </div>

                  <div className="flex flex-wrap gap-2">
                    <button
                      type="button"
                      onClick={() => handleFinalize(item.exitId)}
                      disabled={!isReady || status?.processed || status?.challenged || finalizingId === item.exitId}
                      className="px-3 py-1.5 rounded-lg text-xs font-medium bg-green-500/20 border border-green-500/50 text-green-400 hover:bg-green-500/30 disabled:opacity-50 disabled:cursor-not-allowed transition-all flex items-center gap-1.5"
                    >
                      {finalizingId === item.exitId && <Loader2 className="w-3 h-3 animate-spin" />}
                      Finalize
                    </button>
                    {item.l1TxHash && (
                      <a
                        href={`https://sepolia.etherscan.io/tx/${item.l1TxHash}`}
                        target="_blank"
                        rel="noopener noreferrer"
                        className="px-3 py-1.5 rounded-lg text-xs font-medium bg-white/5 text-gray-300 hover:bg-white/10 border border-white/10 transition-all flex items-center gap-1"
                      >
                        L1 Tx <ExternalLink className="w-3 h-3" />
                      </a>
                    )}
                  </div>
                </div>
              )
            })}
          </div>
        )}
      </div>
    </div>
  )
}
