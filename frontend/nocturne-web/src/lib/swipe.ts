import { useEffect, useRef } from 'react';
import type { RefObject } from 'react';

type Swipes = {
  // Pulled down from the top, like putting a sheet away.
  onDown?: () => void;
  // 1 for the next, -1 for the one before. False when there is none, and it springs back.
  onSide?: (step: 1 | -1) => boolean;
};

const EDGE = 24; // left to the phone's own back swipe
const EASE = 'transform 0.24s cubic-bezier(0.2, 0.75, 0.2, 1)';

// Lets a finger move a sheet. A pull down only counts while its content is scrolled to the top.
export function useSwipe(sheet: RefObject<HTMLElement | null>, swipes: Swipes, on = true) {
  const now = useRef(swipes);
  now.current = swipes;
  useEffect(() => {
    const el = sheet.current;
    if (!el || !on) return;
    let from: { x: number; y: number; at: number; top: boolean } | null = null;
    let axis: 'x' | 'y' | 'no' | null = null;
    let moved = 0;
    // Followed on what was touched: when that is replaced halfway, it still hears the finger.
    let held: EventTarget | null = null;
    const drop = () => {
      held?.removeEventListener('touchmove', move as EventListener);
      held?.removeEventListener('touchend', end as EventListener);
      held?.removeEventListener('touchcancel', end as EventListener);
      held = null;
    };
    const part = () => (axis === 'x' ? (el.querySelector<HTMLElement>('[data-slide]') ?? el) : el);
    const put = (t: string, how = EASE) => {
      part().style.transition = how;
      part().style.transform = t;
    };

    const start = (e: TouchEvent) => {
      if (from && axis && axis !== 'no') put('');
      drop();
      from = null;
      axis = null;
      moved = 0;
      const t = e.touches[0], hit = e.target as HTMLElement;
      if (e.touches.length > 1 || t.clientX < EDGE || t.clientX > innerWidth - EDGE || hit.closest('input, textarea, select')) return;
      let top = true;
      for (let n: HTMLElement | null = hit; n && el.contains(n); n = n.parentElement) if (n.scrollTop > 0) top = false;
      from = { x: t.clientX, y: t.clientY, at: e.timeStamp, top };
      held = hit;
      held.addEventListener('touchmove', move as EventListener, { passive: false });
      held.addEventListener('touchend', end as EventListener);
      held.addEventListener('touchcancel', end as EventListener);
    };
    const move = (e: TouchEvent) => {
      if (!from || axis === 'no') return;
      const dx = e.touches[0].clientX - from.x, dy = e.touches[0].clientY - from.y;
      if (!axis) {
        if (Math.hypot(dx, dy) < 4) return;
        const side = Math.abs(dx) > Math.abs(dy) * 1.3;
        axis = side ? (now.current.onSide ? 'x' : 'no') : dy > 0 && from.top && now.current.onDown ? 'y' : 'no';
        if (axis === 'no') return;
      }
      if (e.cancelable) e.preventDefault();
      moved = axis === 'x' ? dx : Math.max(0, dy);
      put(axis === 'x' ? `translateX(${moved}px)` : `translateY(${moved}px)`, 'none');
    };
    const end = (e: TouchEvent) => {
      drop();
      if (!from || !axis || axis === 'no') return;
      const fast = Math.abs(moved) / Math.max(1, e.timeStamp - from.at) > 0.45 && Math.abs(moved) > 30;
      const far = Math.abs(moved) > (axis === 'x' ? 90 : 130);
      from = null;
      if (e.type === 'touchcancel' || !(fast || far)) return put('');
      if (axis === 'y') {
        put('translateY(100%)');
        window.setTimeout(() => now.current.onDown?.(), 180);
        return;
      }
      const step = moved < 0 ? 1 : -1;
      if (!now.current.onSide?.(step)) return put('');
      // The next one comes in from the side it was pulled from.
      put(`translateX(${step * 48}px)`, 'none');
      requestAnimationFrame(() => requestAnimationFrame(() => put('')));
    };

    el.addEventListener('touchstart', start, { passive: true });
    return () => {
      el.removeEventListener('touchstart', start);
      drop();
    };
  }, [sheet, on]);
}
