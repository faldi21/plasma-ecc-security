/**
 * One-time setup for Jalur B (Nguyen pairing accumulator). Generates a fresh
 * secret trapdoor `s`, derives the public srsG2S parameter, and prints both
 * in the exact form needed to (1) configure the backend and (2) deploy
 * RootChainUTXONguyen.
 *
 * Run with: npm run generate:nguyen-setup   (from backend/)
 *
 * ⚠️  The printed `s` is SENSITIVE — it is the permanent trapdoor for this
 * deployment's accumulator (see NguyenAccumulatorService.ts docs). Paste it
 * into .env as NGUYEN_SECRET_S and do not share/commit/log it anywhere else.
 * Re-running this script generates a NEW unrelated secret — only do so
 * before the first deployment, never after RootChainUTXONguyen is live.
 */
import { NguyenAccumulatorService } from '../accumulator/NguyenAccumulatorService.js';

function main() {
  const accumulator = new NguyenAccumulatorService();
  const srsG2S = accumulator.getSrsG2S();
  const s = accumulator.serialize().s;

  console.log('=== Jalur B setup values ===');
  console.log('');
  console.log('⚠️  SENSITIVE — paste into backend/.env, do not share or commit:');
  console.log(`NGUYEN_SECRET_S=${s}`);
  console.log('');
  console.log('Public — pass as constructor/env args to script/DeployUTXONguyen.s.sol:');
  console.log(`NGUYEN_SRS_G2_X1=${srsG2S.x1}`);
  console.log(`NGUYEN_SRS_G2_X0=${srsG2S.x0}`);
  console.log(`NGUYEN_SRS_G2_Y1=${srsG2S.y1}`);
  console.log(`NGUYEN_SRS_G2_Y0=${srsG2S.y0}`);
  console.log('');
  console.log('After deploying, also set ROOT_CHAIN_UTXO_NGUYEN_ADDRESS and');
  console.log('PLASMA_CHAIN_UTXO_NGUYEN_ADDRESS in .env.');
}

main();
