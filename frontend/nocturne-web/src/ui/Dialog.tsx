import { useEffect, useRef } from 'react';
import type { ReactNode } from 'react';
import { createPortal } from 'react-dom';
import { X } from 'lucide-react';
import { cn } from '../lib/cn';
import { useSwipe } from '../lib/swipe';

type Size = 'sm' | 'md' | 'lg' | 'xl';

interface DialogProps {
  open: boolean;
  onClose: () => void;
  size?: Size;
  title?: ReactNode;
  sub?: ReactNode;
  children: ReactNode;
  // Buttons rendered bottom-right, under the body.
  actions?: ReactNode;
  // No padding around the body (for content that lays itself out).
  flush?: boolean;
}

const maxWidths: Record<Size, string> = {
  sm: 'sm:max-w-[440px]',
  md: 'sm:max-w-[560px]',
  lg: 'sm:max-w-[760px]',
  xl: 'sm:max-w-[1040px]',
};

// A bottom sheet on phones, a centred 24px card on larger screens. Portalled to body so a
// blurred sticky header never clips it.
export function Dialog({ open, onClose, size = 'md', title, sub, children, actions, flush = false }: DialogProps) {
  useEffect(() => {
    if (!open) return;
    const onKey = (e: KeyboardEvent) => {
      if (e.key === 'Escape') {
        e.stopPropagation();
        onClose();
      }
    };
    window.addEventListener('keydown', onKey, true);
    const prev = document.body.style.overflow;
    document.body.style.overflow = 'hidden';
    return () => {
      window.removeEventListener('keydown', onKey, true);
      document.body.style.overflow = prev;
    };
  }, [open, onClose]);

  const card = useRef<HTMLDivElement>(null);
  useSwipe(card, { onDown: onClose }, open);

  if (!open) return null;

  return createPortal(
    <div className="fixed inset-0 z-[70] flex items-end justify-center sm:items-center sm:p-6" role="dialog" aria-modal="true">
      <div className="fade-in absolute inset-0 bg-black/70" onClick={onClose} />
      <div
        ref={card}
        className={cn(
          'modal-in relative flex w-full max-h-[92dvh] flex-col rounded-t-xl bg-surface shadow-modal sm:max-h-[88vh] sm:rounded-xl',
          maxWidths[size],
        )}
      >
        {(title || sub) && (
          <div className="flex items-start justify-between gap-3 px-6 pt-6 pb-2">
            <div className="min-w-0">
              {title && <h3 className="text-[18px] font-semibold tracking-[-0.02em] text-ink">{title}</h3>}
              {sub && <p className="mt-1 text-[13.5px] leading-[1.5] text-mute">{sub}</p>}
            </div>
            <button type="button" onClick={onClose} aria-label="Close" className="-mr-2 -mt-1 grid h-11 w-11 sm:h-9 sm:w-9 shrink-0 place-items-center rounded-md hover:bg-canvas cursor-pointer">
              <X size={17} />
            </button>
          </div>
        )}
        {!title && !sub && (
          <button type="button" onClick={onClose} aria-label="Close" className="absolute right-4 top-4 z-10 grid h-11 w-11 sm:h-9 sm:w-9 place-items-center rounded-md bg-surface/90 hover:bg-canvas cursor-pointer">
            <X size={17} />
          </button>
        )}
        <div className={cn('min-h-0 flex-1 overflow-y-auto overscroll-contain', !flush && 'px-6 pb-6 pt-2')}>{children}</div>
        {actions && <div className="flex flex-wrap justify-end gap-2 px-6 pb-[calc(24px+env(safe-area-inset-bottom))] pt-2 max-sm:[&>button]:flex-1">{actions}</div>}
      </div>
    </div>,
    document.body,
  );
}
