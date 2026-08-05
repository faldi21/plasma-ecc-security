import { useState, useEffect, useCallback } from 'react'
import { useAccount, useWalletClient } from 'wagmi'
import { parseEther, formatEther, type Address, type Hex } from 'viem'
import { cn } from '../../utils'
import { getNguyenContractConfig, getBackendApiUrl, type NguyenContractConfig } from '../../utils/config'
import PlasmaChainUTXONguyenABI from '../../abis/PlasmaChainUTXONguyen.json'
import { Send, Loader2, CheckCircle, AlertCircle, Wallet, Clock, Coins } from 'lucide-react'
import { l2PublicClient, PREDEFINED_ACCOUNTS, relaySignedTransfer } from './shared'

interface UTXO {
  utxoId: Hex
  amount: bigint
}

export function JalurBTransfer() {
  const { address: connectedAddress, isConnected } = useAccount()
  const { data: walletClient } = useWalletClient()

  const [toAddress, setToAddress] = useState<string>(PREDEFINED_ACCOUNTS[0].address)
  const [amount, setAmount] = useState('')
  const [isCustomAddress, setIsCustomAddress] = useState(false)
  const [config, setConfig] = useState<NguyenContractConfig | null>(null)
  const [configError, setConfigError] = useState<string | null>(null)

  const [userUtxos, setUserUtxos] = useState<UTXO[]>([])
  const [totalBalance, setTotalBalance] = useState(0n)
  const [isLoadingUtxos, setIsLoadingUtxos] = useState(false)

  const [isTransferring, setIsTransferring] = useState(false)
  const [transferStatus, setTransferStatus] = useState<'idle' | 'signing' | 'submitting' | 'success' | 'error'>('idle')
  const [errorMessage, setErrorMessage] = useState<string | null>(null)
  const [outputCount, setOutputCount] = useState(0)

  const backendUrl = getBackendApiUrl()

  useEffect(() => {
    getNguyenContractConfig().then(setConfig).catch((e) => setConfigError(e.message))
  }, [])

  const fetchUtxos = useCallback(async () => {
    if (!connectedAddress || !config) return
    setIsLoadingUtxos(true)
    try {
      const utxoIds = (await l2PublicClient.readContract({
        address: config.PLASMA_CHAIN_UTXO_NGUYEN_ADDRESS as Address,
        abi: PlasmaChainUTXONguyenABI,
        functionName: 'getUnspentUtxos',
        args: [connectedAddress],
      } as any)) as Hex[]

      const utxos: UTXO[] = []
      let total = 0n
      for (const utxoId of utxoIds) {
        const u = (await l2PublicClient.readContract({
          address: config.PLASMA_CHAIN_UTXO_NGUYEN_ADDRESS as Address,
          abi: PlasmaChainUTXONguyenABI,
          functionName: 'getUtxo',
          args: [utxoId],
        } as any)) as any
        const utxoToken = u.token as Address
        if (utxoToken.toLowerCase() === config.PLASMA_TOKEN_ADDRESS.toLowerCase()) {
          utxos.push({ utxoId, amount: u.amount as bigint })
          total += u.amount as bigint
        }
      }
      setUserUtxos(utxos)
      setTotalBalance(total)
    } catch (e) {
      console.error('Failed to fetch Jalur B L2 UTXOs:', e)
    } finally {
      setIsLoadingUtxos(false)
    }
  }, [connectedAddress, config])

  useEffect(() => {
    fetchUtxos()
    const interval = setInterval(fetchUtxos, 5000)
    return () => clearInterval(interval)
  }, [fetchUtxos])

  const handleSubmit = async (e: React.FormEvent) => {
    e.preventDefault()
    if (!connectedAddress || !amount || !toAddress || !config || !walletClient) return

    setIsTransferring(true)
    setTransferStatus('signing')
    setErrorMessage(null)
    setOutputCount(0)

    try {
      const parsedAmount = parseEther(amount)
      setTransferStatus('submitting')
      const { outputUtxoIds } = await relaySignedTransfer({
        config,
        connectedAddress,
        walletClient,
        to: toAddress as Address,
        amount: parsedAmount,
        backendUrl,
      })

      setOutputCount(outputUtxoIds.length)
      setTransferStatus('success')
      setAmount('')
      fetchUtxos()
    } catch (err: any) {
      console.error('Jalur B transfer failed:', err)
      setErrorMessage(err.message || 'Transfer failed')
      setTransferStatus('error')
    } finally {
      setIsTransferring(false)
    }
  }

  if (!isConnected) {
    return (
      <div className="flex flex-col items-center justify-center p-12 text-center space-y-4 bg-white/5 rounded-xl border border-white/10">
        <Wallet className="w-12 h-12 text-gray-500" />
        <h3 className="text-xl font-semibold">Wallet Not Connected</h3>
        <p className="text-gray-400">Please connect your wallet to make transfers.</p>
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

  const amountBigInt = amount ? parseEther(amount) : 0n
  const isInsufficientBalance = amountBigInt > totalBalance && amount !== ''
  const maxBalance = formatEther(totalBalance)

  return (
    <div className="w-full max-w-md mx-auto space-y-6">
      <form onSubmit={handleSubmit} className="space-y-6 bg-black/40 backdrop-blur-xl p-8 rounded-2xl border border-white/10 shadow-2xl">
        <div className="space-y-2">
          <h3 className="text-xl font-bold bg-gradient-to-r from-fuchsia-400 to-purple-500 bg-clip-text text-transparent flex items-center gap-2">
            <Send className="w-5 h-5 text-fuchsia-400" />
            Jalur B UTXO Transfer
          </h3>
          <p className="text-sm text-gray-400">Sign the transfer with your wallet; the operator relays it to L2 and adds it to the pairing accumulator.</p>
        </div>

        <div className="space-y-4">
          <div className="space-y-2">
            <label className="text-xs font-medium text-gray-500 uppercase tracking-wider">From</label>
            <div className="p-3 rounded-lg bg-white/5 border border-white/10 text-sm font-mono text-gray-300 break-all">{connectedAddress}</div>
          </div>

          <div className="p-3 rounded-lg bg-white/5 border border-white/10 flex justify-between items-center">
            <div className="flex items-center gap-2">
              <Coins className="w-4 h-4 text-yellow-500" />
              <span className="text-sm text-gray-400">Available UTXOs:</span>
            </div>
            <div className="flex items-center gap-2">
              {isLoadingUtxos ? (
                <Loader2 className="w-4 h-4 animate-spin text-gray-500" />
              ) : (
                <>
                  <span className="font-mono font-medium">{userUtxos.length}</span>
                  <span className="text-gray-500">|</span>
                  <span className="font-mono font-medium text-fuchsia-400">{maxBalance} PLASMA</span>
                </>
              )}
            </div>
          </div>

          <div className="space-y-2">
            <label className="text-xs font-medium text-gray-500 uppercase tracking-wider">To</label>
            <div className="space-y-2">
              <select
                className="w-full p-3 rounded-lg bg-black/50 border border-white/10 text-sm focus:outline-none focus:border-fuchsia-500/50 transition-colors"
                value={isCustomAddress ? 'custom' : toAddress}
                onChange={(e) => {
                  if (e.target.value === 'custom') {
                    setIsCustomAddress(true)
                    setToAddress('')
                  } else {
                    setIsCustomAddress(false)
                    setToAddress(e.target.value)
                  }
                }}
              >
                {PREDEFINED_ACCOUNTS.map((acc) => (
                  <option key={acc.address} value={acc.address}>
                    {acc.label}
                  </option>
                ))}
                <option value="custom">Custom Address...</option>
              </select>
              {isCustomAddress && (
                <input
                  type="text"
                  placeholder="0x..."
                  className="w-full p-3 rounded-lg bg-black/50 border border-white/10 text-sm font-mono focus:outline-none focus:border-fuchsia-500/50 transition-colors"
                  value={toAddress}
                  onChange={(e) => setToAddress(e.target.value)}
                />
              )}
            </div>
          </div>

          <div className="space-y-2">
            <div className="flex justify-between items-center">
              <label className="text-xs font-medium text-gray-500 uppercase tracking-wider">Amount</label>
              <span className="text-xs text-gray-400">Balance: {maxBalance} PLASMA</span>
            </div>
            <div className="relative">
              <input
                type="number"
                step="0.0001"
                placeholder="0.00"
                className={cn(
                  'w-full p-3 pr-20 rounded-lg bg-black/50 border text-lg font-mono focus:outline-none transition-colors',
                  isInsufficientBalance ? 'border-red-500/50 focus:border-red-500' : 'border-white/10 focus:border-fuchsia-500/50'
                )}
                value={amount}
                onChange={(e) => setAmount(e.target.value)}
                disabled={isTransferring}
              />
              <div className="absolute right-3 top-1/2 -translate-y-1/2 flex items-center gap-2">
                <button
                  type="button"
                  onClick={() => setAmount(maxBalance)}
                  className="text-xs font-medium text-fuchsia-400 hover:text-fuchsia-300 transition-colors px-2 py-1 rounded hover:bg-fuchsia-500/10"
                  disabled={isTransferring}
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
            {!isInsufficientBalance && userUtxos.length > 0 && (
              <p className="text-xs text-gray-500 flex items-center gap-1">
                <Clock className="w-3 h-3" />
                Signed transfer, relayed by operator to L2. A block is submitted automatically shortly after.
              </p>
            )}
          </div>
        </div>

        {errorMessage && transferStatus === 'error' && (
          <div className="p-3 rounded-lg bg-red-500/10 border border-red-500/20 text-red-400 text-sm flex items-start gap-2">
            <AlertCircle className="w-4 h-4 mt-0.5 shrink-0" />
            <span>{errorMessage}</span>
          </div>
        )}

        {transferStatus === 'signing' && (
          <div className="p-3 rounded-lg bg-yellow-500/10 border border-yellow-500/20 text-yellow-400 text-sm flex items-center gap-2">
            <Loader2 className="w-4 h-4 animate-spin" />
            <span>Please sign the message in your wallet...</span>
          </div>
        )}

        {transferStatus === 'submitting' && (
          <div className="p-3 rounded-lg bg-blue-500/10 border border-blue-500/20 text-blue-400 text-sm flex items-center gap-2">
            <Loader2 className="w-4 h-4 animate-spin" />
            <span>Submitting transfer (L2 write + one L1 confirmation to close the double-exit gap)...</span>
          </div>
        )}

        {transferStatus === 'success' && (
          <div className="p-3 rounded-lg bg-green-500/10 border border-green-500/20 text-green-400 text-sm space-y-2">
            <div className="flex items-center gap-2">
              <CheckCircle className="w-4 h-4" />
              <span>Transfer successful!</span>
            </div>
            {outputCount > 0 && (
              <div className="pl-6 text-xs opacity-70">
                <p>Created {outputCount} new UTXO(s) on L2. A block will be submitted automatically within ~10s so the recipient can exit.</p>
              </div>
            )}
          </div>
        )}

        <button
          type="submit"
          disabled={!config || isTransferring || !amount || !toAddress || isInsufficientBalance || userUtxos.length === 0}
          className="w-full py-3 rounded-lg bg-gradient-to-r from-fuchsia-500 to-purple-600 text-white font-medium hover:opacity-90 disabled:opacity-50 disabled:cursor-not-allowed transition-all shadow-lg shadow-fuchsia-500/20 flex items-center justify-center gap-2"
        >
          {isTransferring ? (
            <>
              <Loader2 className="w-4 h-4 animate-spin" />
              Processing...
            </>
          ) : (
            <>
              Send Tokens
              <Send className="w-4 h-4" />
            </>
          )}
        </button>
      </form>
    </div>
  )
}
