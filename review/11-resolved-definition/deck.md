# The resolved definition

## What the OpenAPI tab shows {#idea}

<!-- at core/src/taxonomy/resolve.cljs from "(ns taxonomy.resolve" until "  (:require" -->
@code core/src/taxonomy/resolve.cljs:1-8

The OpenAPI tab shows a schema as OpenAPI YAML with every `$ref` and `allOf`
replaced by what it stands for. It is not the exported text: an element
shows its primitives, not the item types it composes; an object shows all
its members, inherited ones too, each resolved in place.

Comments say where a part comes from when it is not the schema's own:
`Value:  # from StringItemType`, `Comments:  # from Measurement`,
`oneOf:  # Unit options from IdentifierTypeItemType`.

## One schema {#resolved}

@code core/src/taxonomy/resolve.cljs::resolved

An object or array inside itself stays a `$ref`, so the text is finite, and
so does one below the depth: the tab opens two levels, like the Example tab,
and the comment names the level that shows it ("open level 3 to see it").

@code core/src/taxonomy/resolve.cljs::why-ref

The comment on such a `$ref` says which of the two it is. A closed one names
its own level, one more than the schemas it is inside, so inside a schema
opened by hand the next one down says level 4.

@code core/src/taxonomy/resolve.cljs::depth-at

A closed `$ref` the reader clicked is opened alone: the tab sends the paths
of the ones it opened, and each gets one more level.

@code core/src/taxonomy/resolve.cljs::resolved-body

Elements and item types are their primitives over the lineage. Objects are
their members, each with the schema that lists it. Arrays are their items;
`items:` names the item's schema.

@code core/src/taxonomy/resolve.cljs::object-variants

An object with variants also has a `oneOf` or `anyOf` list. Each entry names
its object and, when inherited, the object it comes from. When several
objects in the lineage have variants, each must hold, so they go under
`allOf`.

@code core/src/taxonomy/resolve.cljs::with-metadata

Description, deprecated and type come first, usage tips last. Empty texts are
left out: here they say nothing.

## Primitives and options {#primitives}

@code core/src/taxonomy/resolve.cljs::primitive-part

Each primitive's declaration, merged over the lineage, notes the item types
that declare it. The options in effect are the narrowest set, and `oneOf`
notes the item type that has it.

@code core/src/taxonomy/model.cljs::primitives

`primitives` (shared with examples) keeps `:sources` per prop and `:owner`
per enumerated field.

@code core/src/taxonomy/resolve.cljs::option-text

An option of a field that is not an array sits under `properties`, with what
it requires of the other primitives, as in the export. An array's options are
its items' values themselves.

@code core/src/taxonomy/resolve.cljs::merge-all

An array whose items must match all of several schemas gets them as one:
members and required together; their enumerations stay under `allOf`, since
each must hold.

## YAML with comments {#yaml}

@code core/src/taxonomy/resolve.cljs::emit

js-yaml cannot write comments, so the text is written here, block style as in
the export. Comments are kept beside the data, keyed by the object and key
they annotate.

@code core/src/taxonomy/resolve.cljs::scalar-text

Each scalar is still written by js-yaml, so strings are quoted as in the
export. A multi-line string is a block scalar, and its comment goes on the
header line, the one place YAML allows it.

@code core/src/taxonomy/resolve.cljs::link

Each key's line can carry a link: a member's key drills into it, as a member
of its object, and a closed `$ref` opens at its path.

@code core/src/taxonomy/resolve.cljs::resolved-in

The text has the schema's name as its top-level key, as it would sit in
`components.schemas`; the data is the definition alone. The result is the data,
the text, and the text's lines split into code and
comment and link, which the app shows without parsing YAML.

## In the app {#app}

<!-- at bridge/bridge.cljs from ";; the same for the resolved definition" to "{:tag \"Definition\" :id id" -->
@code bridge/bridge.cljs:193-202

The bridge answers from the cached model. Depth null is all of it, for Copy
and Download; Portfolio comes to about 27 MB.

@code src/Main.elm::loadDefinition

The tab asks for the opened depth; Open level asks again one deeper.

@code src/Main.elm::definitionView

Thousands of lines are plain HTML, not elm-ui rows.

@code src/Main.elm::yamlLines

The lines are highlighted with the JSON view's colours: schema names blue,
primitives brown, OpenAPI keywords green, strings navy, numbers and booleans
purple, comments grey. A block scalar's lines are all string.

@code src/Main.elm::yamlTokens

A line is an item's dash, a key and a value. The writer quotes any value with
`: ` in it, so the first `: ` ends the key.

@code src/Main.elm::yamlKey

A member's key drills into it, as in the Example tab; the tab stays open.

@code src/Main.elm::update.OpenDefinitionAt

A click on a closed `$ref` adds its path to the opened ones and asks again;
the rest stays as it was.

@code src/Main.elm::yamlLine

A line's leading spaces become a hanging indent, so a long description wraps
under itself.

## The code box {#code-box}

@code src/Main.elm::codeBox

Both the OpenAPI and Example tabs show their code in a box like GitHub's: it
scrolls inside itself (at most 70% of the window high), and its copy button
stays in the corner. Copy gives the whole text, not just the opened levels.

@code src/Main.elm::copyIcon

The icon is two overlapping bordered boxes, so it needs no SVG package.

# Tests

## The text is the data {#tests}

<!-- at core/test/taxonomy/resolve_test.cljs from "(test \"every schema's resolved definition" until "(defn- resolved-validator" -->
@code core/test/taxonomy/resolve_test.cljs:21-28

Every schema's text reads back as its data, so the comments are only
comments.

<!-- at core/test/taxonomy/resolve_test.cljs from "(test \"resolved definitions accept" until "(test \"comments name" -->
@code core/test/taxonomy/resolve_test.cljs:46-59

With every schema replaced by its resolved definition, every full example
still validates, and what the file rejects is still rejected: an option the
lineage does not offer, a unit's pattern.

<!-- at core/test/taxonomy/resolve_test.cljs from "(test \"comments name" until "(test \"an object inside itself" -->
@code core/test/taxonomy/resolve_test.cljs:61-111

Comments are pinned for an element, an item type, inherited members and an
array.
