import { useState, useEffect } from 'react'
import { useAccount, useWriteContract, useWaitForTransactionReceipt, useReadContract, useChainId, useSwitchChain } from 'wagmi'
import { parseEther, formatEther, type Address, parseEventLogs } from 'viem'
import { sepolia } from 'wagmi/chains'
import { cn } from '../../utils'
import { getNguyenContractConfig, type NguyenContractConfig } from '../../utils/config'
import RootChainUTXONguyenABI from '../../abis/RootChainUTXONguyen.json'
import PlasmaTokenABI from '../../abis/PlasmaToken.json'
import { ArrowDownCircle, Loader2, CheckCircle, AlertCircle, Wallet, Network } from 'lucide-react'

export function JalurBDeposit() {
  const { address: connectedAddress, isConnected } = useAccount()
  const chainId = useChainId()
  const { switchChain } = useSwitchChain()

  const [amount, setAmount] = useState('')
  const [step, setStep] = useState<'input' | 'approving' | 'depositing' | 'success'>('input')
  const [config, setConfig] = useState<NguyenContractConfig | null>(null)
  const [configError, setConfigError] = useState<string | null>(null)
  const [utxoId, setUtxoId] = useState<string | null>(null)

  useEffect(() => {
    getNguyenContractConfig().then(setConfig).catch((e) => setConfigError(e.message))
  }, [])

  const { data: approveHash, isPending: isApprovePending, writeContract: writeApprove, error: approveError } = useWriteContract()
  const { data: depositHash, isPending: isDepositPending, writeContract: writeDeposit, error: depositError } = useWriteContract()

  const { isLoading: isApproveConfirming, isSuccess: isApproveConfirmed } = useWaitForTransactionReceipt({ hash: approveHash })
  const { isLoading: isDepositConfirming, isSuccess: isDepositConfirmed, data: depositReceipt } = useWaitForTransactionReceipt({ hash: depositHash })

  const { data: balance } = useReadContract({
    address: config?.PLASMA_TOKEN_ADDRESS as Address,
    abi: PlasmaTokenABI.abi,
    functionName: 'balanceOf',
    args: connectedAddress ? [connectedAddress] : undefined,
    query: { enabled: !!connectedAddress && chainId === sepolia.id && !!config },
  })

  const { refetch: refetchAllowance } = useReadContract({
    address: config?.PLASMA_TOKEN_ADDRESS as Address,
    abi: PlasmaTokenABI.abi,
    functionName: 'allowance',
    args: connectedAddress && config ? [connectedAddress, config.ROOT_CHAIN_UTXO_NGUYEN_ADDRESS as Address] : undefined,
    query: { enabled: !!connectedAddress && chainId === sepolia.id && !!config },
  })

  const handleApprove = (e: React.FormEvent) => {
    e.preventDefault()
    if (!connectedAddress || !amount || !config) return
    try {
      writeApprove({
        address: config.PLASMA_TOKEN_ADDRESS as Address,
        abi: PlasmaTokenABI.abi,
        functionName: 'approve',
        args: [config.ROOT_CHAIN_UTXO_NGUYEN_ADDRESS as Address, parseEther(amount)],
        chainId: sepolia.id,
      })
      setStep('approving')
    } catch (err) {
      console.error('Approve failed', err)
    }
  }

  const handleDeposit = () => {
    if (!connectedAddress || !amount || !config) return
    try {
      writeDeposit({
        address: config.ROOT_CHAIN_UTXO_NGUYEN_ADDRESS as Address,
        abi: RootChainUTXONguyenABI,
        functionName: 'deposit',
        args: [config.PLASMA_TOKEN_ADDRESS as Address, parseEther(amount)],
        chainId: sepolia.id,
      })
      setStep('depositing')
    } catch (err) {
      console.error('Deposit failed', err)
    }
  }

  useEffect(() => {
    if (isApproveConfirmed) {
      refetchAllowance()
      handleDeposit()
    }
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [isApproveConfirmed])

  useEffect(() => {
    if (isDepositConfirmed && depositReceipt) {
      try {
        const logs = parseEventLogs({ abi: RootChainUTXONguyenABI, logs: depositReceipt.logs, eventName: 'DepositCreated' })
        if (logs.length > 0) setUtxoId((logs[0] as any).args.utxoId)
      } catch (e) {
        console.warn('Failed to parse DepositCreated log', e)
      }
      setStep('success')
      setAmount('')
    }
  }, [isDepositConfirmed, depositReceipt])

  if (!isConnected) {
    return (
      <div className="flex flex-col items-center justify-center p-12 text-center space-y-4 bg-white/5 rounded-xl border border-white/10">
        <Wallet className="w-12 h-12 text-gray-500" />
        <h3 className="text-xl font-semibold">Wallet Not Connected</h3>
        <p className="text-gray-400">Please connect your wallet to make deposits.</p>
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

  const isWrongNetwork = chainId !== sepolia.id

  return (
    <div className="w-full max-w-md mx-auto">
      <div className="space-y-6 bg-black/40 backdrop-blur-xl p-8 rounded-2xl border border-white/10 shadow-2xl">
        <div className="space-y-2">
          <h3 className="text-xl font-bold bg-gradient-to-r from-fuchsia-400 to-purple-500 bg-clip-text text-transparent flex items-center gap-2">
            <ArrowDownCircle className="w-5 h-5 text-fuchsia-400" />
            Deposit to Layer 2 (Jalur B)
          </h3>
          <p className="text-sm text-gray-400">Move tokens from Sepolia to Plasma L2. Creates a new UTXO tracked by the pairing accumulator.</p>
        </div>

        <div className="space-y-4">
          <div className="p-3 rounded-lg bg-white/5 border border-white/10 flex justify-between items-center">
            <span className="text-sm text-gray-400">L1 Balance:</span>
            <span className="font-mono font-medium">{balance ? formatEther(balance as bigint) : '0'} PLASMA</span>
          </div>

          <div className="space-y-2">
            <label className="text-xs font-medium text-gray-500 uppercase tracking-wider">Amount</label>
            <div className="relative">
              <input
                type="number"
                step="0.0001"
                placeholder="0.00"
                className="w-full p-3 rounded-lg bg-black/50 border border-white/10 text-lg font-mono focus:outline-none focus:border-fuchsia-500/50 transition-colors"
                value={amount}
                onChange={(e) => setAmount(e.target.value)}
                disabled={step !== 'input' && step !== 'success'}
              />
              <div className="absolute right-3 top-1/2 -translate-y-1/2 text-sm font-medium text-gray-500">PLASMA</div>
            </div>
          </div>
        </div>

        {(approveError || depositError) && (
          <div className="p-3 rounded-lg bg-red-500/10 border border-red-500/20 text-red-400 text-sm flex items-start gap-2">
            <AlertCircle className="w-4 h-4 mt-0.5 shrink-0" />
            <span>{(approveError || depositError)?.message.split('\n')[0]}</span>
          </div>
        )}

        {(step === 'approving' || step === 'depositing') && (
          <div className="space-y-3">
            <div className="flex items-center gap-3 text-sm">
              <div
                className={cn(
                  'w-6 h-6 rounded-full flex items-center justify-center border',
                  step === 'approving' ? 'border-fuchsia-500 text-fuchsia-500' : 'border-green-500 bg-green-500/20 text-green-500'
                )}
              >
                {step === 'approving' && (isApprovePending || isApproveConfirming) ? <Loader2 className="w-3 h-3 animate-spin" /> : '1'}
              </div>
              <div className="flex flex-col">
                <span className={step === 'approving' ? 'text-white' : 'text-gray-500'}>Approve Tokens</span>
                {step === 'approving' && (
                  <span className="text-xs text-fuchsia-400">{isApprovePending ? 'Waiting for signature...' : isApproveConfirming ? 'Confirming transaction...' : ''}</span>
                )}
              </div>
            </div>
            <div className="w-0.5 h-4 bg-white/10 ml-3" />
            <div className="flex items-center gap-3 text-sm">
              <div className={cn('w-6 h-6 rounded-full flex items-center justify-center border', step === 'depositing' ? 'border-fuchsia-500 text-fuchsia-500' : 'border-white/10 text-gray-500')}>
                {step === 'depositing' && (isDepositPending || isDepositConfirming) ? <Loader2 className="w-3 h-3 animate-spin" /> : '2'}
              </div>
              <div className="flex flex-col">
                <span className={step === 'depositing' ? 'text-white' : 'text-gray-500'}>Deposit to L2 (Create UTXO)</span>
                {step === 'depositing' && (
                  <span className="text-xs text-fuchsia-400">{isDepositPending ? 'Waiting for signature...' : isDepositConfirming ? 'Confirming transaction...' : ''}</span>
                )}
              </div>
            </div>
          </div>
        )}

        {step === 'success' && (
          <div className="p-3 rounded-lg bg-green-500/10 border border-green-500/20 text-green-400 text-sm flex flex-col gap-2">
            <div className="flex items-center gap-2">
              <CheckCircle className="w-4 h-4" />
              <span>Deposit successful! UTXO will appear on L2 shortly.</span>
            </div>
            {depositHash && (
              <div className="pl-6 text-xs opacity-80 break-all">
                <p>TX: {depositHash}</p>
                <a href={`https://sepolia.etherscan.io/tx/${depositHash}`} target="_blank" rel="noopener noreferrer" className="underline hover:text-green-300 mt-1 inline-block">
                  View on Etherscan
                </a>
              </div>
            )}
            {utxoId && (
              <div className="pl-6 text-xs opacity-80">
                <p>UTXO ID: {utxoId.slice(0, 20)}...</p>
              </div>
            )}
          </div>
        )}

        {isWrongNetwork ? (
          <button
            type="button"
            onClick={() => switchChain({ chainId: sepolia.id })}
            className="w-full py-3 rounded-lg bg-yellow-500/20 border border-yellow-500/50 text-yellow-500 font-medium hover:bg-yellow-500/30 transition-all flex items-center justify-center gap-2"
          >
            <Network className="w-4 h-4" />
            Switch to Sepolia
          </button>
        ) : (
          <button
            onClick={handleApprove}
            disabled={!config || (step !== 'input' && step !== 'success') || !amount}
            className="w-full py-3 rounded-lg bg-gradient-to-r from-fuchsia-500 to-purple-600 text-white font-medium hover:opacity-90 disabled:opacity-50 disabled:cursor-not-allowed transition-all shadow-lg shadow-fuchsia-500/20 flex items-center justify-center gap-2"
          >
            {step === 'approving' || step === 'depositing' ? (
              <>
                <Loader2 className="w-4 h-4 animate-spin" />
                Processing...
              </>
            ) : (
              <>
                Start Deposit
                <ArrowDownCircle className="w-4 h-4" />
              </>
            )}
          </button>
        )}
      </div>
    </div>
  )
}
