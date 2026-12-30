export type Bean = { type: string; label: string; color: string; count: number; thresholds: number[] };
export type PublicPlayer = { id: string; name: string; seat: number; coins: number; fields: string[][]; is_host: boolean };
export type Snapshot = {
  id: string; code: string; status: 'lobby'|'playing'|'finished'; phase: string;
  current_player_id: string|null; turn_number: number; deck_count: number; discard_count: number;
  market: string[]; players: PublicPlayer[]; hand: string[]; me: string;
  log: { at: string; message: string }[];
};
