import { keccak256, encodePacked, type Hex } from 'viem';

const ZERO_ROOT = ('0x' + '00'.repeat(32)) as Hex;

/**
 * Commutative pair hash — matches OpenZeppelin's Hashes.commutativeKeccak256,
 * which is what MerkleProof.verify (used on-chain in RootChainUTXO) relies on.
 * Order of construction doesn't need to match any particular on-chain tree —
 * verify() only replays this same commutative hash along the proof path.
 */
function hashPair(a: Hex, b: Hex): Hex {
  return a.toLowerCase() < b.toLowerCase()
    ? keccak256(encodePacked(['bytes32', 'bytes32'], [a, b]))
    : keccak256(encodePacked(['bytes32', 'bytes32'], [b, a]));
}

/**
 * Minimal off-chain Merkle tree for Jalur A exit inclusion proofs.
 * Leaves are raw bytes32 (utxoId / txHash), not pre-hashed — mirrors the
 * convention already used by MerkleAccumulator.sol (`element` as leaf).
 */
export class MerkleTreeService {
  private readonly layers: Hex[][];

  constructor(leaves: Hex[]) {
    this.layers = MerkleTreeService.buildLayers(leaves);
  }

  private static buildLayers(leaves: Hex[]): Hex[][] {
    if (leaves.length === 0) {
      return [[ZERO_ROOT]];
    }

    const layers: Hex[][] = [leaves];
    let current = leaves;

    while (current.length > 1) {
      const next: Hex[] = [];
      for (let i = 0; i < current.length; i += 2) {
        if (i + 1 < current.length) {
          next.push(hashPair(current[i], current[i + 1]));
        } else {
          // Odd node out — carried up unchanged to the next level.
          next.push(current[i]);
        }
      }
      layers.push(next);
      current = next;
    }

    return layers;
  }

  getRoot(): Hex {
    const topLayer = this.layers[this.layers.length - 1];
    return topLayer[0];
  }

  /** Sibling path for `leaf`, verifiable on-chain via OZ MerkleProof.verify. */
  getProof(leaf: Hex): Hex[] {
    let index = this.layers[0].findIndex((l) => l.toLowerCase() === leaf.toLowerCase());
    if (index === -1) {
      throw new Error('Leaf not found in Merkle tree');
    }

    const proof: Hex[] = [];
    for (let level = 0; level < this.layers.length - 1; level++) {
      const layer = this.layers[level];
      const isRightNode = index % 2 === 1;
      const siblingIndex = isRightNode ? index - 1 : index + 1;
      if (siblingIndex < layer.length) {
        proof.push(layer[siblingIndex]);
      }
      index = Math.floor(index / 2);
    }

    return proof;
  }
}

export default MerkleTreeService;
