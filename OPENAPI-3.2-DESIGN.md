# Design Guide: OB Elements through Item Type Composition (OpenAPI 3.2.1)

This guide describes how the Orange Button taxonomy is structured under OpenAPI 3.2.1, after moving from the OpenAPI 3.0.0 `Master-OB-OpenAPI.json`.
The 3.2.1 taxonomy is the YAML file `Master-OB-OpenAPI.yaml`, written by the taxonomy editor in a canonical format (section 4.11).

---

## 1. What is an OB Element?

An **OB Element** is one datum made up of (up to) six **primitives**:

| Primitive   | Purpose                                                    |
|-------------|------------------------------------------------------------|
| `Value`     | The datum itself                                           |
| `Unit`      | Unit of the value (or identifier scheme, e.g. `UUID`)      |
| `Decimals`  | Number of meaningful digits relative to the decimal point  |
| `Precision` | Number of significant figures                              |
| `StartTime` | Start of the period (or the instant) the value represents  |
| `EndTime`   | End of the period the value represents                     |

Examples of OB Elements: `ProdName`, `ProdType`, `FileFolderURL`.

Each OB Element has an **OpenAPI type**, which is the data type of its `Value`: `string`, `number`, `integer`, `boolean`, or an array of one of these.

## 2. The previous design (OpenAPI 3.0.0)

In the 3.0.0 file, the data type of `Value` was determined by two things:

1. The **Taxonomy Element** of the OB Element (`TaxonomyElementString`, `TaxonomyElementNumber`, `TaxonomyElementArrayString`, ...).
   It defined the OpenAPI type and which primitives are used.
2. The **Item Type** of the OB Element, named in the custom `x-ob-item-type` keyword.

3.0.0 JSON:

```json
"ProdName": {
  "allOf": [
    { "$ref": "#/components/schemas/TaxonomyElementString" },
    { "type": "object",
      "description": "...",
      "x-ob-item-type": "StringItemType",
      ...
    }
  ]
}
```

The same in YAML:

```yaml
ProdName:
  allOf:
    - $ref: '#/components/schemas/TaxonomyElementString'
    - type: object
      description: '...'
      x-ob-item-type: StringItemType
      ...
```

In the 3.0.0 file, Item Types and Item Type Groups were not schemas.
They lived in the top-level extension objects `x-ob-item-types` (enums and units) and `x-ob-item-type-groups` (unit subsets), so standard OpenAPI tooling could not validate against them.

## 3. The design: Item Type composition

The core rules:

1. **Item Types are OpenAPI schema definitions** whose fields are the primitives (`Value`, `Unit`, `Decimals`, ...).
   - The custom `x-ob-item-type` and `x-ob-item-type-group` keywords are **removed**.
2. **Item Types compose OB Elements through `allOf`.**
   Every OB Element composes exactly one basic Item Type (section 4.1).
3. **Item Types may compose other Item Types through `allOf`**, and add their own restrictions (section 4.6).
   This replaces Item Type Groups, which are no longer a separate notion.
4. The `TaxonomyElement*` schemas are **no longer needed** and are removed.

The OB Element's type and constraints now come entirely from standard JSON Schema, so any OpenAPI 3.2 / JSON Schema 2020-12 validator enforces them.

---

## 4. Examples

The YAML in this section is written as the editor writes it (section 4.11), with long texts shortened to `'...'`.

### 4.1 Basic Item Types

```yaml
StringItemType:
  description: A string value.
  type: object
  properties:
    Value:
      type: string
  required:
  - Value
  x-ob-usage-tips: ''
```

`IntegerItemType` and `BooleanItemType` are defined in the same way (with `type: integer` and `type: boolean` for `Value`).

```yaml
NumberItemType:
  description: A number, with optional Decimals and Precision.
  type: object
  properties:
    Decimals:
      type: integer
    Precision:
      type: integer
    Value:
      type: number
  required:
  - Value
  x-ob-usage-tips: ''
```

Every basic Item Type requires `Value`, because nothing is communicated without it.
The eight basic Item Types are `StringItemType`, `NumberItemType`, `IntegerItemType`, `BooleanItemType` and their array forms (section 4.8).

### 4.2 Enumerations from Item Types

Enumerated values are written as a `oneOf` list.
Each entry of the list is one enumeration value, and gives its `const`, label (`title`) and `description` on the primitive it constrains:

```yaml
ProdTypeItemType:
  description: The type of a product, such as a cell, module, or inverter.
  type: object
  properties:
    Value:
      type: string
  required:
  - Value
  oneOf:
  - properties:
      Value:
        const: ProdCell        # ID
        title: Cell            # label
        description: '...'     # description
  ...
  x-ob-usage-tips: ''
```

The types of the primitives are set once in the `properties` next to the `oneOf`, and apply to every entry.
Every `const` must have that OpenAPI type, and must match the primitive's `format` or `pattern` if it has one.
Every entry has a `title` and a `description`, written as `''` when there is nothing to say.
Entries are sorted by `const`.
An Item Type's `oneOf` enumerates one primitive: `oneOf` accepts an instance only when exactly one entry matches, so a list with entries on both `Unit` and `Value` would accept nothing.

Mapping from the 3.0.0 `x-ob-item-types` entries:

| 3.0.0 (`x-ob-item-types.<Name>.enums.<ID>`) | 3.2.1 (`oneOf` entry)          |
|---------------------------------------------|--------------------------------|
| key `<ID>`                                  | `properties.Value.const`       |
| `label`                                     | `properties.Value.title`       |
| `description`                               | `properties.Value.description` |


### 4.3 An enumerated OB Element: `ProdType`

```yaml
ProdType:
  description: The type of product
  allOf:
  - $ref: '#/components/schemas/StringItemType'
  - $ref: '#/components/schemas/ProdTypeItemType'
  x-ob-usage-tips: ''
```

### 4.4 A validated Item Type: `IdentifierTypeItemType`

Identifiers use the same `oneOf` form as enumerations (section 4.2), with the entries on `Unit` instead of `Value`.
The `Unit` names the identifier scheme, and each scheme's entry can also give a validator for `Value`:

```yaml
IdentifierTypeItemType:
  description: An identifier, where Unit names the identifier scheme and Value is the identifier in that scheme.
  type: object
  properties:
    Unit:
      type: string
    Value:
      type: string
  required:
  - Unit
  oneOf:
  - properties:
      Unit:
        const: DUNS
        title: DUNS
        description: '...'
      Value:
        pattern: ^[0-9]{9}$
  - properties:
      Unit:
        const: LEI
        title: Legal Entity Identifier
        description: '...'
      Value:
        pattern: ^[0-9A-Za-z]{20}$
  - properties:
      Unit:
        const: ProdCode
        title: ProdCode
        description: ''
  - properties:
      Unit:
        const: UUID
        title: UUID
        description: ''
      Value:
        pattern: ^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$
  ...
  x-ob-usage-tips: ''
```

The `Unit` of an instance selects its entry, and its `Value` must pass that entry's validator.
Schemes without a fixed format (such as `ProdCode` and `Other`) define only `Unit`, so any string is accepted as their `Value`.
An entry may constrain another primitive with a `format` or a `pattern`, never both, and only a primitive declared as a string.
A primitive that already has a `format` or `pattern` in its Item Type takes no per-entry one.
The entries of an array primitive (section 4.8) are bare values, so they cannot carry validators.

### 4.5 A validated OB Element: `ProdID`

```yaml
ProdID:
  description: The identifier of the product
  allOf:
  - $ref: '#/components/schemas/StringItemType'
  - $ref: '#/components/schemas/IdentifierTypeItemType'
  x-ob-usage-tips: ''
```

More `Value` validators are possible (`pattern`, `format`, `minimum`/`maximum`, `minLength`/`maxLength`, ...).
The slides point to <https://swagger.io/docs/specification/v3_0/data-models/data-types/>.
Note that OpenAPI 3.2 uses JSON Schema 2020-12, which also allows keywords that 3.0 did not, such as `const`, used above.
The editor supports `format` and `pattern` today.

### 4.6 Item Types compose Item Types

A unit Item Type uses the same `oneOf` form, with one entry per unit on `Unit`:

```yaml
MassItemType:
  description: The mass item type represents the mass of an object which can be measured.
  type: object
  properties:
    Unit:
      type: string
  required:
  - Unit
  oneOf:
  - properties:
      Unit:
        const: g
        title: Gram
        description: Gram
  - properties:
      Unit:
        const: kg
        title: Kilogram
        description: Kilogram
  ...
  x-ob-usage-tips: ''
```

Any Item Type may compose other Item Types with `allOf` and add its own restrictions in a last `allOf` entry.
A subset of an Item Type's units, which the 3.0.0 file called an Item Type Group, is one use of this: an Item Type that composes the parent and narrows `Unit` with its own `oneOf`:

```yaml
MassUnitItemType:
  description: 'Restriction of MassItemType to only units of mass: g, kg, t, kt, Mt, Gt'
  allOf:
  - $ref: '#/components/schemas/MassItemType'
  - properties:
      Unit:
        type: string
    oneOf:
    - properties:
        Unit:
          const: Gt
          title: Gigatonne
          description: Thousand Million Tonnes (Metric Tonnes, Metric Tons)
    ...
  x-ob-usage-tips: ''
```

Because `allOf` requires both schemas to hold, a `Unit` must match an entry of `MassItemType` *and* an entry of `MassUnitItemType`, so only the narrowed set is accepted.
The entries repeat the parent's `title` and `description`, because every entry has both (section 4.2).
The last `allOf` entry does not repeat `type: object` or `required`, because the parent already sets them.
Its lack of a `type` is also what marks the schema as an Item Type rather than an OB Object, whose own `allOf` entry is `type: object`.
`description` and `x-ob-usage-tips` sit at the top level, as for every Item Type.

Restrictions combined this way must be compatible, so that an instance can satisfy all of them.
These rules hold for every OB Element and Item Type over everything it composes, at any depth:

- **Types agree.**
  Every declaration of a primitive has the same type, and is an array in all of them or in none.
- **One format, one pattern.**
  A primitive has at most one `format` and at most one `pattern` across the composition, never both.
- **Enumerations narrow.**
  An Item Type offers only entries of the Item Types it composes.
  Two Item Types composed side by side, neither composing the other, must have nested entry sets, so the narrower set is the one in effect.
- **Entry validators agree.**
  An entry's validators (section 4.4) are the same as the same entry's in any Item Type it composes.
- **Entries fit everywhere they are used.**
  An entry's `const` meets the type, `format` and `pattern` of its primitive in every schema that composes it, not only in its own Item Type.
- **No cycles.**
  No schema composes itself, directly or through others.
  (An OB Object may contain itself as a member; that is not composition.)

The editor checks these rules as edits are made, and offers only the compatible entries when an enumeration is narrowed.

Mapping from the 3.0.0 file:

| 3.0.0                                                        | 3.2.1                                 |
|--------------------------------------------------------------|---------------------------------------|
| `x-ob-item-types.<Name>.units.<ID>` (`label`, `description`) | `oneOf` entry with `properties.Unit` (`const`, `title`, `description`) |
| `x-ob-item-type-groups.<Group>` (`type`, `group`)            | Item Type schema: `allOf` of parent Item Type + `oneOf` of the group's units |

### 4.7 A decimal OB Element: `Mass`

```yaml
Mass:
  description: The mass of the parent object
  allOf:
  - $ref: '#/components/schemas/NumberItemType'
  - $ref: '#/components/schemas/MassUnitItemType'
  x-ob-usage-tips: ''
```

An OB Element's `allOf` lists its basic Item Type first, then the other Item Types by name, with `TimeIntervalItemType` last (section 4.9).

### 4.8 Array Item Types

A basic array Item Type defines `Value` as an array of one OpenAPI type:

```yaml
StringArrayItemType:
  description: A list of string values.
  type: object
  properties:
    Value:
      type: array
      items:
        type: string
  required:
  - Value
  x-ob-usage-tips: ''
```

An empty array is a meaningful `Value`, for example that there are no displays.
`IntegerArrayItemType` and `BooleanArrayItemType` are defined in the same way, with `type: integer` and `type: boolean` for the items.
`NumberArrayItemType` also has `Decimals` and `Precision`, as `NumberItemType` does, and they apply to every number in the array:

```yaml
NumberArrayItemType:
  description: A list of numbers, with optional Decimals and Precision that apply to every number.
  type: object
  properties:
    Decimals:
      type: integer
    Precision:
      type: integer
    Value:
      type: array
      items:
        type: number
  required:
  - Value
  x-ob-usage-tips: ''
```

Array OB Elements represent a multiselect from an enumeration.
The `oneOf` form of section 4.2 cannot be used for their values, because its entries describe an object, and array items are bare values.
Instead, the enumeration is written directly on `items`, with `type` next to the `oneOf`:

```yaml
DisplayTypeItemType:
  description: The types of display, such as LCD or web.
  type: object
  properties:
    Value:
      type: array
      items:
        type: string
        oneOf:
        - const: LCD
          title: LCD
          description: ''
        - const: RemoteDisplay
          title: Remote Display
          description: Display attached to meter via cable.
        ...
      uniqueItems: true
  required:
  - Value
  x-ob-usage-tips: ''
```

`uniqueItems: true` rejects a value that is selected more than once.

```yaml
DisplayTypes:
  description: '...'
  allOf:
  - $ref: '#/components/schemas/StringArrayItemType'
  - $ref: '#/components/schemas/DisplayTypeItemType'
  x-ob-usage-tips: ''
```

An enumeration Item Type is written for the use it has: either a single `Value` (section 4.2) or an array `Value` (this section).
If the same enumeration is ever needed for both, the value list will have to be duplicated or moved into a shared schema.

### 4.9 Date and time Item Types

`DateItemType` and `DateTimeItemType` give the format of a string `Value` with the standard `format` keyword:

```yaml
DateItemType:
  description: A calendar date, such as 2022-03-18.
  type: object
  properties:
    Value:
      type: string
      format: date
  required:
  - Value
  x-ob-usage-tips: ''
```

```yaml
DateTimeItemType:
  description: A date and time with a time zone offset, such as 2025-06-02T12:00:00-08:00.
  type: object
  properties:
    Value:
      type: string
      format: date-time
  required:
  - Value
  x-ob-usage-tips: ''
```

`format: date` and `format: date-time` are the RFC 3339 formats `full-date` and `date-time`, which are profiles of ISO 8601.
A date-time must include a time zone offset, written as `Z` or `±hh:mm`.
In JSON Schema 2020-12, `format` is an annotation by default, so a validator only rejects a badly formatted value when it is configured to check formats.

`StartTime` and `EndTime` are declared by their own Item Type, `TimeIntervalItemType`, and are date-times:

```yaml
TimeIntervalItemType:
  description: The period of time that a value represents, from StartTime to EndTime, or the instant StartTime when EndTime is left out.
  type: object
  properties:
    EndTime:
      type: string
      format: date-time
    StartTime:
      type: string
      format: date-time
  x-ob-usage-tips: ''
```

Neither primitive is required, as in the 3.0.0 `TaxonomyElement*` schemas.
An OB Element that can be given for a period of time composes `TimeIntervalItemType` with `allOf`, last after its other Item Types:

```yaml
EnergyAC:
  description: '...'
  allOf:
  - $ref: '#/components/schemas/NumberItemType'
  - $ref: '#/components/schemas/EnergyItemType'
  - $ref: '#/components/schemas/TimeIntervalItemType'
  x-ob-usage-tips: ''
```

An OB Element that holds only a year, such as `YearBuilt`, uses `IntegerItemType` instead of `DateItemType`.

### 4.10 Documentation fields

Every schema carries two documentation fields, even when they are empty:

| Field             | Purpose                                   | Required |
|-------------------|-------------------------------------------|----------|
| `description`     | What the schema is; may be empty          | yes      |
| `x-ob-usage-tips` | How to use the schema; may be empty       | yes      |

OB Elements and Item Types have them at the top level, next to `allOf` or `type`.
OB Objects and arrays of them, such as `Product` and `Products`, have them inside their own `allOf` entry, next to `type`:

```yaml
Aggregator:
  allOf:
  - $ref: '#/components/schemas/Entity'
  - type: object
    description: '...'
    properties:
      AggregatorID:
        $ref: '#/components/schemas/AggregatorID'
      ...
    x-ob-usage-tips: ''
```

`x-ob-usage-tips` has no standard equivalent, so it stays an extension.
An empty `description` is allowed, but the editor flags it as something to fill in.

The taxonomy has **no `examples`**.
The 3.0.0 `x-ob-sample-value` is not carried over, and the 3.2.1 file has no `examples` keyword.
Instead, the taxonomy editor generates sample instances from the schemas themselves, following their enumerations, patterns and formats, so a sample can never fall out of date with its schema.

### 4.11 The canonical file

`Master-OB-OpenAPI.yaml` is written by the taxonomy editor, and a file that the editor reads and writes back without edits comes out byte for byte the same.
A CI check rejects a hand edit that breaks this format, so that diffs between versions show only real changes.

- **Order.**
  Schemas, and the fields in each `properties`, are sorted by name.
  Enumeration entries are sorted by `const`.
  An OB Element's `allOf` lists its basic Item Type, then other Item Types by name, then `TimeIntervalItemType`; an Item Type's or OB Object's `allOf` lists the schemas it composes or extends by name, then its own entry.
- **Keys.**
  Each schema has `description` first, then its structure (`allOf`, or `type`, `properties`, `required` and `oneOf`), then `x-ob-usage-tips` last.
  Inside an OB Object's or array's own `allOf` entry the order is `type`, `description`, `properties` or `items`, `x-ob-usage-tips`.
  `info` lists `version`, `title`, `description`.
- **YAML style.**
  Lists are not indented under their key, strings are single-quoted only where YAML needs it, and long strings stay on one line.

---

## 5. Converting an OB Element from 3.0.0 (checklist)

For each OB Element in `components/schemas`:

1. Drop the `$ref` to `TaxonomyElement<Type>`.
2. Replace it with the **basic Item Type** that matches the old Taxonomy Element's `Value` type (`StringItemType`, `NumberItemType`, `IntegerItemType`, `BooleanItemType`, `StringArrayItemType`, `NumberArrayItemType`, `IntegerArrayItemType`, `BooleanArrayItemType`).
3. If the old `x-ob-item-type` is not just the basic type, add a `$ref` to that Item Type (now a schema).
   If it had an `x-ob-item-type-group`, reference the Item Type that replaces the group (section 4.6) instead.
4. Move `description` and `x-ob-usage-tips` to the OB Element itself, next to `allOf`.
   Add `x-ob-usage-tips: ''` if it is missing.
5. Delete `x-ob-sample-value`, `x-ob-item-type` and `x-ob-item-type-group`.

Before:

```yaml
ProdType:
  allOf:
    - $ref: '#/components/schemas/TaxonomyElementString'
    - type: object
      description: The type of product
      x-ob-item-type: ProdTypeItemType
      x-ob-usage-tips: ''
      x-ob-sample-value:
        Value: ProdModule
      x-ob-item-type-group: ''
```

After:

```yaml
ProdType:
  description: The type of product
  allOf:
  - $ref: '#/components/schemas/StringItemType'
  - $ref: '#/components/schemas/ProdTypeItemType'
  x-ob-usage-tips: ''
```

## 6. Summary of changes from the 3.0.0 `Master-OB-OpenAPI.json`


| Area                                | OpenAPI 3.0.0                                   | OpenAPI 3.2.1                                 |
|-------------------------------------|-------------------------------------------------|-----------------------------------------------|
| `openapi` version                   | `3.0.0`                                         | `3.2.1`                                       |
| File                                | `Master-OB-OpenAPI.json`                        | `Master-OB-OpenAPI.yaml`, in the editor's canonical format |
| Value type and primitives           | `TaxonomyElement*` schemas                      | Basic Item Type schemas                       |
| Item Types                          | `x-ob-item-types` extension (not validated)     | Schemas in `components/schemas`               |
| Enums                               | `enums` map with `label` / `description`        | `oneOf` entries with `Value` `const` / `title` / `description`, all three always present |
| Units                               | `units` map with `label` / `description`        | `oneOf` entries with `Unit` `const` / `title` / `description`, all three always present |
| Item Type Groups                    | `x-ob-item-type-groups` extension               | Item Types that compose other Item Types with `allOf` and narrow their `oneOf` |
| Array enums                         | `TaxonomyElementArray*` + enum Item Type        | `items` with `oneOf` of `const`, plus `uniqueItems: true` |
| Element → Item Type link            | `x-ob-item-type`, `x-ob-item-type-group`        | `allOf` of `$ref`s                            |
| Sample values                       | `x-ob-sample-value` (one, may be empty)         | None; the editor generates samples from the schemas |
| Descriptions                        | Missing on some schemas                         | `description` on every schema, possibly empty |
| Usage tips                          | `x-ob-usage-tips` inside the second `allOf` entry | `x-ob-usage-tips` on every schema, always present |
| Dates and times                     | `DateItemType`, `DateTimeItemType` described as ISO 8601 | `format: date` / `format: date-time` on `Value` |
| `StartTime`, `EndTime`              | In every `TaxonomyElement*` schema              | `TimeIntervalItemType`, `format: date-time`   |


## 7. Open questions (not covered by the slides)

- **Identifier validators**: which `IdentifierTypeItemType` schemes (`UUID`, `UPC`, `ProdCode`, `Other`, `LEI`, `PEN`, `DID`, `DUNS`, `DPP_EU`, `FEIN`, `UEI`) get a `Value` validator, and what is each pattern?
  The LEI and DUNS patterns in section 4.4 follow the formats in their descriptions (20 alphanumeric characters, nine digits).

## 8. To do

- **OB Elements that compose `TimeIntervalItemType`**: only the OB Elements that need `StartTime` and `EndTime` compose `TimeIntervalItemType`, and a list of them will be provided later.
  The 3.0.0 file's sample values used `StartTime` in 21 OB Elements, such as `EnergyAC`, `WindSpeed` and `ProjectedSavingsAmt`.
