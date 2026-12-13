# An item type's own primitives

## Own and inherited {#own}

An item type declares some primitives itself and inherits the rest from the
item types it composes. The value card's table shows them merged; in edit
mode the item type's own ones get controls under it. Inherited ones are
edited on the item type they come from, which the table links to.

<!-- at src/Main.elm valueCard -->
@code src/Main.elm:3316-3436

## One edit per change {#edits}

Every control applies at once as one `UpsertItemTypeProperty` with the whole
declaration, so Undo takes back exactly that change. `toProperty` turns a
row from the query into the edit's shape. Turning off Array also clears
Unique items; choosing a type other than string clears the format and
pattern, which only strings may have.

<!-- at src/Main.elm primitiveEditor -->
@code src/Main.elm:3085-3160
<!-- at src/Main.elm toProperty -->
@code src/Main.elm:1466-1468
<!-- at src/Main.elm update/SetPrimitive -->
@code src/Main.elm:1125-1131

## The pattern field {#pattern}

The pattern is a draft field like any other (deck 06): applied when it loses
focus, emptied to remove it, refused with the reason under it. The core
refuses a pattern JavaScript cannot compile (deck 02).

<!-- at src/Main.elm fieldEdit -->
@code src/Main.elm:1410-1458

## Declaring a primitive {#declare}

The Declare buttons add the primitives the item type lacks. A new declaration
copies what the lineage already declares, so it agrees with it (a rule
requires that); otherwise it takes the usual shape: Value a required string,
Decimals and Precision integers, StartTime and EndTime date-times.

<!-- at src/Main.elm newPrimitive -->
@code src/Main.elm:3056-3082
<!-- at src/Main.elm primitiveProps -->
@code src/Main.elm:3051-3053

# Per-option constraints

## Structured constraints {#structured}

An option can require something of another primitive: Unit `Digits` requires
Value to match `^[0-9]+$`. The options query returns each option's
constraints as a JSON array, which Elm decodes into records, so the view can
offer Remove on each one.

<!-- at src/Taxonomy.elm optionsSql -->
@code src/Taxonomy.elm:297-302
<!-- at src/Taxonomy.elm OptionConstraint -->
@code src/Taxonomy.elm:268-273
<!-- at src/Taxonomy.elm embedded -->
@code src/Taxonomy.elm:329-337

## Which primitives may be constrained {#constrainable}

Only string primitives with no format or pattern anywhere in the lineage:
the rules let only those take a per-option one. The form offers just those,
so most refusals cannot happen; if the primitive later gets a pattern of its
own, the rule refuses that edit and says why.

<!-- at src/Main.elm constrainable -->
@code src/Main.elm:2953-2960
<!-- at core/sql/checks.sql from "-- check: option_props_agree" until "-- check: const_value" -->
@code core/sql/checks.sql:135-172

## The form {#form}

"+ Constraint" opens a small form for one option: the primitive, a format or
a pattern. The form's state lives in the model (`ConstraintForm`) and closes
when the edit goes in, or shows the reason when it does not.

<!-- at src/Main.elm ConstraintForm -->
@code src/Main.elm:166-174
<!-- at src/Main.elm optionConstraints -->
@code src/Main.elm:2963-2988
<!-- at src/Main.elm constraintFormView -->
@code src/Main.elm:2991-3018
<!-- at src/Main.elm update/SubmitConstraint -->
@code src/Main.elm:1142-1170

# Tests

## In the browser {#tests}

`prims.spec.mjs` creates a bare item type, declares Value and Unit, changes
the type and the array flags, is refused an invalid pattern, adds a Unit
option with a constraint on Value, is refused a pattern that conflicts with
it, and checks that the example follows the constraint.

@code e2e/prims.spec.mjs
