# Inventory verification example

This standalone Blood package demonstrates verification of a cumulative
inventory count. A successful update submits one typed storage request.
An update that exceeds the unsigned 32-bit limit keeps the previous total
and submits no request.

The example uses a deterministic storage recorder to exercise the declared
request contract. Each engine reports the resulting total and how many
requests it issued. The Lean specification gives the expected result for
each test and supplies the success and overflow propositions used by the
proof checker.

Follow the [qualification procedure](../../docs/reference/userproof.md)
to build the example and retain per-target evidence.
