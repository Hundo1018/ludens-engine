// A merchant: conditions, effects, echo text, diverts between knots.
VAR gold = 12
VAR war_known = false

-> shop

=== shop ===
Merchant: Welcome, traveller.
Merchant: Need anything?
* {gold >= 10} [Buy a sword]
  ~ gold -= 10
  Merchant: A fine blade.
  -> shop_again
* {not war_known} Ask about the war[.], quietly.
  ~ war_known = true
  Merchant: Dark times. The pass is closed.
  -> shop_again
+ [Leave] -> farewell

=== shop_again ===
Merchant: Anything else?
* {gold >= 10} [Buy another sword]
  ~ gold -= 10
  -> farewell
+ [Leave] -> farewell

=== farewell ===
Merchant: Safe roads.
-> END
