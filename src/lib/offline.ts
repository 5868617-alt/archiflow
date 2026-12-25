// Working on a building site with no signal: findings written while offline wait on the phone
// (this browser only) and are sent when the connection is back. Stored per browser in localStorage,
// so every read and write is wrapped – a private window simply keeps them in memory until sent.
import { useEffect, useState } from 'react';
import type * as T from '../data/types';

export function useOnline() {
  const [on, setOn] = useState(() => (typeof navigator === 'undefined' ? true : navigator.onLine));
  useEffect(() => {
    const up = () => setOn(true), down = () => setOn(false);
    window.addEventListener('online', up); window.addEventListener('offline', down);
    return () => { window.removeEventListener('online', up); window.removeEventListener('offline', down); };
  }, []);
  return on;
}

export type QueuedFinding = { finding: T.SiteFinding; isNew: boolean; photoData?: string; at: string };
const KEY = 'archiflow.site.queue.v1';
let memory: QueuedFinding[] = [];
const read = (): QueuedFinding[] => { try { return JSON.parse(localStorage.getItem(KEY) || '[]'); } catch { return memory; } };
const write = (q: QueuedFinding[]) => { memory = q; try { localStorage.setItem(KEY, JSON.stringify(q)); } catch { /* full or blocked: stays in memory */ } window.dispatchEvent(new Event('archiflow:site-queue')); };

export const queued = (visitId?: string) => read().filter((x) => !visitId || x.finding.visitId === visitId);
export const enqueueFinding = (x: QueuedFinding) => write([...read().filter((y) => y.finding.id !== x.finding.id), x]);
export const dropQueued = (id: string) => write(read().filter((y) => y.finding.id !== id));
export function useQueue(visitId: string) {
  const [q, setQ] = useState(() => queued(visitId));
  useEffect(() => { const f = () => setQ(queued(visitId)); window.addEventListener('archiflow:site-queue', f); return () => window.removeEventListener('archiflow:site-queue', f); }, [visitId]);
  return q;
}
export function dataUrlToFile(data: string, name: string): File {
  const bin = atob(data.split(',')[1]); const bytes = new Uint8Array(bin.length);
  for (let i = 0; i < bin.length; i++) bytes[i] = bin.charCodeAt(i);
  return new File([bytes], name, { type: 'image/jpeg' });
}
