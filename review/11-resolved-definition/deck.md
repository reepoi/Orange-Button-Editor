# The OpenAPI tab

## What the tab shows {#idea}

<!-- at core/src/taxonomy/resolve.cljs from "(ns taxonomy.resolve" until "  (:require" -->
@code core/src/taxonomy/resolve.cljs:1-10

The OpenAPI tab shows a schema as the file writes it, in the compact form
(deck 01, Syntax sugar). Every `$ref` to an element is
replaced by that element's resolved definition, its item types merged into
its primitives. Parents and `$ref`s to objects, arrays and item types stay as
written, and link to their schema, so nothing nests and the text is short.

Comments name an inlined element where its name would be lost (`items:  #
AnswerOption`), and where a primitive or an enumeration comes from:
`Value:  # from StringItemType`, `oneOf:  # Unit enumeration from
IdentifierTypeItemType`.

## One schema {#definition}

@code core/src/taxonomy/resolve.cljs::definition-data

An element is its resolved definition. Any other schema is its body from the
exporter, sugared, with its elements inlined. There is no core view: once its
elements are resolved, a schema is in neither form, and Export gives the core
form of the whole file.

@code core/src/taxonomy/export.cljs::schema-json

The exporter builds one schema's core-form body with the same code as the
whole file, from that schema's rows only.

@code core/src/taxonomy/resolve.cljs::inlined

The walk replaces each `$ref` to an element. A member's key is the element's
name already, so only an item or a list entry gets a comment naming it. The
shown object's members drill into them.

@code core/src/taxonomy/resolve.cljs::element-body

Description, deprecated and type come first, usage tips last. An inlined
element's empty texts are left out: there they say nothing.

## Primitives and enumeration constants {#primitives}

@code core/src/taxonomy/resolve.cljs::primitive-part

Each primitive's declaration, merged over the lineage, notes the item types
that declare it. The enumeration constants in effect are the narrowest set, and `oneOf`
notes the item type that has it. An enumeration of one required primitive, whose constants constrain nothing else, sits under that
primitive, as sugar writes it.

@code core/src/taxonomy/model.cljs::primitives

`primitives` (shared with examples) keeps `:sources` per prop and `:owner`
per enumerated field.

@code core/src/taxonomy/resolve.cljs::enum-const-text

An enumeration constant at the top sits under `properties`, with what it requires of the
other primitives, as in the export. An array's enumeration constants, and those under their
primitive, are the values themselves.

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
of its object, and a `$ref` goes to the schema it names.

@code core/src/taxonomy/resolve.cljs::definition-in

The text has the schema's name as its top-level key, as it would sit in
`components.schemas`; the data is the definition alone. The result is the
data, the text, and the text's lines split into code, comment and link,
which the app shows without parsing YAML.

## In the app {#app}

<!-- at bridge/bridge.cljs from ";; the OpenAPI tab's definition" to "{:tag \"Definition\" :id id" -->
@code bridge/bridge.cljs:375-384

The bridge answers from the cached model and the workspace's connection;
Copy and Download get the same text.

@code src/Main.elm::loadDefinition

The tab asks for the selected schema.

@code src/Main.elm::definitionView

Download, a line on what the text is, and the code. The lines are plain HTML, not elm-ui rows.

@code src/Main.elm::yamlLines

The lines are highlighted with the JSON view's colours: schema names blue,
primitives brown, OpenAPI keywords green, strings navy, numbers and booleans
purple, comments grey. A block scalar's lines are all string.

@code src/Main.elm::yamlTokens

A line is an item's dash, a key and a value. The writer quotes any value with
`: ` in it, so the first `: ` ends the key. A `$ref`'s value goes to its
schema.

@code src/Main.elm::yamlKey

A member's key drills into it, as in the Example tab; the tab stays open.

@code src/Main.elm::yamlLine

A line's leading spaces become a hanging indent, so a long description wraps
under itself.

## The code box {#code-box}

@code src/Main.elm::codeBox

Both the OpenAPI and Example tabs show their code in a box like GitHub's: it
is as tall as its code, down to the bottom of the panel at most, then
scrolls inside itself; its copy button stays in the corner.

@code src/Main.elm::restOfHeight

The tab's view takes the height left below the header, whatever its content,
and the box shrinks into it: flex-basis 0 and min-height 0 undo elm-ui's
sizing to content.

@code src/Main.elm::copyIcon

The icon is two overlapping bordered boxes, so it needs no SVG package.

# Tests

## The text is the data {#tests}

<!-- at core/test/taxonomy/resolve_test.cljs from "(test \"every schema's definition reads back" until "(defn- definition-validator" -->
@code core/test/taxonomy/resolve_test.cljs:21-28

Every schema's text reads back as its data, so the comments
are only comments.

<!-- at core/test/taxonomy/resolve_test.cljs from "(test \"definitions accept" until "(test \"only $refs to elements" -->
@code core/test/taxonomy/resolve_test.cljs:46-60

With every schema replaced by its definition, every full example still
validates, and what the file rejects is still rejected: an enumeration constant the
lineage does not offer, a unit's pattern, an enumeration constant of an inlined member.

<!-- at core/test/taxonomy/resolve_test.cljs from "(test \"only $refs to elements" until "(test \"a member's key drills" -->
@code core/test/taxonomy/resolve_test.cljs:62-112

What is inlined and what stays a `$ref`, and the comments for
an element, its enumeration constants and an item type.
