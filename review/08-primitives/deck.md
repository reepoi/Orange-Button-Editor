# An item type's own primitives

## Own and inherited {#own}

@code src/View/Primitive.elm::valueCard

An item type declares some primitives itself and inherits the rest from the item types it composes.
The value card's summary shows them merged, in both modes; in Edit mode the item type's own ones get controls under it, each noting the item types that also declare it and any that require it anyway.
Inherited ones are edited on the item type they come from, which the summary links to.

## One edit per change {#edits}

@code src/View/Primitive.elm::primitiveEditor

Every control applies at once as one `UpsertItemTypeProperty` with the whole declaration, so Undo takes back exactly that change.
Turning off Array also clears Unique items; choosing a type other than string clears the format and pattern, which only strings may have.

@code src/Fields.elm::toProperty

`toProperty` turns a row from the query into the edit's shape.

@code src/Update/Editor.elm::update.SetPrimitive

The message carries the whole new declaration.

## The validation {#format}

@code src/View/Primitive.elm::formatEditor

Validation is how a primitive's values are limited: a pattern, date or date-time for a string, and an enumeration for Value and Unit.
The word is JSON Schema's: `pattern`, `format` and `enum` are all validation keywords there, and neither spec has a narrower word for format and pattern alone.
Choosing enumeration shows the primitive's own values (Value, Title, Description, Constraints) under it; once it has values, the other choices are greyed out until they are removed.
With nothing set, a Unit shows enumeration and a Value a pattern (`enumerationByDefault`).

## StartTime and EndTime {#times}

@code src/Fields.elm::isTime

These two are always date-times, which a rule checks (deck 01).

@code src/View/Primitive.elm::primitiveEditor

So they are offered no type, array or validation.
Only an opened file can hold one that is something else; the editor then says so and offers "Make it one".

## The pattern field {#pattern}

@code src/Fields.elm::fieldEdit.FPattern

The pattern is a draft field like any other (deck 06): applied when it loses focus, emptied to remove it, refused with the reason under it.

@code core/src/taxonomy/edit.cljs::valid-pattern!

The core refuses a pattern JavaScript cannot compile (deck 02).

## Declaring a primitive {#declare}

@code src/Taxonomy.elm::primitiveProps

The Declare buttons add the primitives the item type lacks, of these six.
An inherited primitive has one too, because constants go only on a primitive declared here: under an inherited Unit the page says "Declare Unit here to narrow its enumeration."

@code core/src/taxonomy/edit.cljs::remove-property!

Remove takes the primitive with its enumeration constants and validation, in one edit that one Undo brings back (deck 02).
Removing the only primitive of an item type that composes none is refused.

@code src/View/Primitive.elm::newPrimitive

A new declaration copies what the lineage already declares, so it agrees with it (a rule requires that); otherwise it takes the usual shape: Value a required string, Decimals and Precision integers, StartTime and EndTime date-times.

# Per-enumeration-value constraints

## Structured constraints {#structured}

An enumeration constant can require something of another primitive: Unit `Digits` requires Value to match `^[0-9]+$`.

@code core/src/taxonomy/queries.cljs::queries

The enumeration constants query, `EnumConsts`, returns each constant's constraints as a JSON array.

@code src/Taxonomy.elm::EnumConstConstraint

Elm decodes them into records, so the view can offer Remove on each one.

@code src/Taxonomy.elm::embedded

`embedded` decodes JSON that arrives as text inside a row.

## Which primitives may be constrained {#constrainable}

@code src/View/Primitive.elm::constrainable

Only string primitives with no format or pattern anywhere in the lineage.
The form offers just those, so most refusals cannot happen.

@code core/sql/checks.sql::check.enum_const_props_agree

The rules let only those take a per-constant one.
If the primitive later gets a pattern of its own, this rule refuses that edit and says why.

## The form {#form}

@code src/View/Primitive.elm::enumConstConstraints

Each enumeration constant lists its constraints, each with Remove.
While some primitive is still free, "+ Validation" opens a small form for that enumeration constant.

@code src/Model.elm::ConstraintForm

The form's state lives in the model: the enumeration constant (field and const), the primitive, a format or a pattern, and the reason if the edit was refused.

@code src/View/Primitive.elm::constraintFormView

The form.

@code src/Update/Editor.elm::update.SubmitConstraint

Submitting applies the edit; the form closes when it goes in, or shows the reason when it does not.

# Tests

## In the browser {#tests}

@code e2e/prims.spec.mjs

`prims.spec.mjs` creates an item type with its first primitive, declares another, changes the type and the array flags, is refused an invalid pattern, adds a Unit enumeration constant with a constraint on Value, is refused a pattern that conflicts with it, and checks that the example follows the constraint.
StartTime is offered no other type or format.
