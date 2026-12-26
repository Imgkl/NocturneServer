import type { HTMLAttributes } from 'react';
import { cn } from '../lib/cn';

// `warn` is the solid ink pill for the one state nobody may miss (a model-written story).
type Tone = 'default' | 'muted' | 'warn' | 'good' | 'new';

interface BadgeProps extends HTMLAttributes<HTMLSpanElement> {
  tone?: Tone;
}

const tones: Record<Tone, string> = {
  default: 'bg-surface text-ink ring-1 ring-inset ring-line-2',
  muted: 'bg-canvas text-mute',
  warn: 'bg-ink text-on-ink',
  good: 'bg-surface text-good ring-1 ring-inset ring-line-2',
  new: 'bg-surface text-ink ring-1 ring-inset ring-line-2',
};

export function Badge({ tone = 'default', className = '', children, ...props }: BadgeProps) {
  return (
    <span
      {...props}
      className={cn('inline-flex h-[22px] shrink-0 items-center gap-1.5 whitespace-nowrap rounded-md px-2 text-[11px] font-semibold leading-none', tones[tone], className)}
    >
      {tone === 'new' && <i className="inline-block h-[7px] w-[7px] rounded-md bg-new" aria-hidden />}
      {children}
    </span>
  );
}
