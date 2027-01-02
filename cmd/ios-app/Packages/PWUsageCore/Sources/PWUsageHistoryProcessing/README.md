# PWUsageHistoryProcessing

Projects five-minute energy readings into solar samples, site-local day labels, billing flows and hourly actuals.
A missing series prevents a complete flow day. Gaps inside a recorded series are valid.
An hour needs twelve distinct aligned readings. Duplicates and invalid readings mark it incomplete.

[PWUsageHistory](../PWUsageHistory/) owns archive files, retention windows, sync and cancellation.
The stored day field names also decode older archives. Preserve them when changing the model.
Run the [portable tests](../../Tests/PWUsageHistoryProcessingTests/) with Linux scope `history`.
