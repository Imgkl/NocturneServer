import { cn } from '../lib/cn';

export function Wordmark({ className = '' }: { className?: string }) {
  return <span className={cn('text-[15px] font-semibold tracking-[-0.3px] text-ink', className)}>Nocturne</span>;
}
