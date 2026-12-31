import Link from "next/link";

import { Metric } from "@/components/ui";
import type { TodayPayments } from "@/lib/data/today";
import { formatMoney, t } from "@/lib/i18n";

/**
 * Money as one number, detail behind a tap (note a5). It is a weekly worry,
 * not a daily one, so it comes last and is never a list.
 *
 * At zero the block stays and says so: like the §8.5 sentence, "nothing is
 * open" is a result, and an absent block would read as "not checked".
 */
export function PaymentsSummary({ payments }: { readonly payments: TodayPayments }) {
  const { outstanding, openBrideCount, otherCurrencyPaymentCount } = payments;
  return (
    <section
      aria-labelledby="payments-heading"
      className="border-wire relative flex min-h-11 items-center justify-between gap-2 border border-dashed p-[11px]"
    >
      <div className="min-w-0">
        <h2 id="payments-heading" className="sr-only">
          {t.today.paymentsLabel}
        </h2>
        <p>
          <Metric className="text-[0.9375rem] font-medium">{formatMoney(outstanding)}</Metric>
        </p>
        <p className="text-graphite text-[0.71875rem]">{t.today.openPayments(openBrideCount)}</p>
        {otherCurrencyPaymentCount > 0 ? (
          <p className="text-graphite text-[0.71875rem]">
            {t.today.otherCurrencyPayments(otherCurrencyPaymentCount)}
          </p>
        ) : null}
      </div>
      <Link
        href="/finances"
        prefetch={false}
        className="border-wire text-graphite shrink-0 border px-[9px] py-1 text-[0.6875rem] after:absolute after:inset-0"
      >
        {t.today.paymentsDetail}
        <span className="sr-only"> · {t.today.paymentsLabel}</span>
      </Link>
    </section>
  );
}
