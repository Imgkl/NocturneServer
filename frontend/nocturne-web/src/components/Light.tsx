import { useEffect, useRef } from 'react';
import { posterUrl } from '../lib/api';
import { cn } from '../lib/cn';

const W = 12, H = 5;

export function Light({ ids, className = '' }: { ids: string[]; className?: string }) {
  const canvas = useRef<HTMLCanvasElement>(null);
  const key = ids.join(' ');
  useEffect(() => {
    const el = canvas.current, ctx = el?.getContext('2d');
    if (!el || !ctx || !key) return;
    let gone = false;
    el.style.opacity = '0';
    const load = (id: string) =>
      new Promise<HTMLImageElement | null>((done) => {
        const img = new Image();
        img.onload = () => done(img);
        img.onerror = () => done(null);
        img.src = posterUrl(id, 'thumb');
      });
    void Promise.all(key.split(' ').map(load)).then((found) => {
      const posters = found.filter((p) => p !== null);
      if (gone || posters.length === 0) return;
      ctx.clearRect(0, 0, W, H);
      ctx.imageSmoothingQuality = 'high';
      const w = W / posters.length;
      posters.forEach((p, i) => ctx.drawImage(p, 0, p.naturalHeight * 0.1, p.naturalWidth, p.naturalHeight * 0.6, i * w, 0, w, H));
      el.style.opacity = '1';
    });
    return () => {
      gone = true;
    };
  }, [key]);
  return (
    <div aria-hidden className={cn('light overflow-hidden', className)}>
      <canvas ref={canvas} width={W} height={H} style={{ opacity: 0 }} />
    </div>
  );
}
