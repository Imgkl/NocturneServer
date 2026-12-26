import { useState } from 'react';
import { posterUrl } from '../lib/api';
import { cn } from '../lib/cn';

export function Poster({ id, size = 'thumb', className = '' }: { id: string; size?: 'thumb' | 'medium'; className?: string }) {
  const [missing, setMissing] = useState(false);
  return (
    <span className={cn('block shrink-0 overflow-hidden bg-canvas', className)}>
      {!missing && <img src={posterUrl(id, size)} alt="" loading="lazy" decoding="async" onError={() => setMissing(true)} className="h-full w-full object-cover" />}
    </span>
  );
}

// A mood by its first three films, cut like frames of a strip.
export function Frames({ ids, className = '' }: { ids: string[]; className?: string }) {
  return (
    <span aria-hidden className={cn('flex shrink-0 gap-px overflow-hidden rounded-[3px]', className)}>
      {[0, 1, 2].map((i) => (
        <span key={ids[i] ?? i} className="block h-full flex-1 overflow-hidden bg-canvas-2">
          {ids[i] && <img src={posterUrl(ids[i], 'thumb')} alt="" loading="lazy" decoding="async" className="h-full w-full object-cover object-[50%_25%]" />}
        </span>
      ))}
    </span>
  );
}
