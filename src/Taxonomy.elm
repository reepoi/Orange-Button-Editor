module Taxonomy exposing
    ( Header
    , Json(..)
    , ListRow
    , EnumConst
    , EnumConstConstraint
    , Primitive
    , Problem
    , Reference
    , User
    , countSql
    , effectiveEnumerations
    , headerDecoder
    , headerSql
    , kindLabel
    , jsonDecoder
    , listRowDecoder
    , membersSql
    , enumConstDecoder
    , namesSql
    , enumConstsSql
    , showConstraints
    , pageSize
    , pageSql
    , primitiveDecoder
    , primitives
    , primitivesSql
    , problemDecoder
    , referenceDecoder
    , referencesSql
    , showConst
    , suggestPageSize
    , suggestSql
    , userDecoder
    , usersSql
    )

{-| The rows the views read, their SQL and decoders. SQL lives here, next to the views that
use it; the bridge only runs read-only statements.
-}

import Dict exposing (Dict)
import Json.Decode as D exposing (Decoder)


type alias Problem =
    { rule : String
    , severity : String
    , name : String
    , detail : String
    }


problemDecoder : Decoder Problem
problemDecoder =
    D.map4 Problem
        (D.field "rule" D.string)
        (D.field "severity" D.string)
        (D.field "name" D.string)
        (D.field "detail" D.string)



-- The list


type alias ListRow =
    { name : String
    , kind : String
    , description : String
    , deprecated : Bool
    }


listRowDecoder : Decoder ListRow
listRowDecoder =
    D.map4 ListRow
        (D.field "name" D.string)
        (D.field "kind" D.string)
        (D.field "description" D.string)
        (flag "deprecated")


pageSize : Int
pageSize =
    100


{-| Rows of the list by keyset: the given number after the last one loaded. After an edit,
the list reloads as many rows as it had, so it does not jump back to the top. -}
pageSql : String -> Int -> String
pageSql where_ limit =
    "SELECT s.name, s.kind, s.description, s.deprecated FROM schema s WHERE (" ++ where_ ++ ") AND s.name > ? ORDER BY s.name LIMIT " ++ String.fromInt limit


{-| An object's members, its own and those it inherits, or an array's items, as rows of the
list: elements, then objects, then arrays, each by name -}
membersSql : String
membersSql =
    """SELECT DISTINCT c.name, c.kind, c.description, c.deprecated,
  CASE c.kind WHEN 'element' THEN 0 WHEN 'object' THEN 1 WHEN 'array' THEN 2 ELSE 3 END AS kind_order
FROM schema s
JOIN lineage l ON l.id = s.id
JOIN schema_reference r ON r.parent_id = l.ancestor_id
JOIN schema c ON c.id = r.child_id
WHERE s.name = ?
  AND ((s.kind = 'object' AND r.relation = 'properties') OR (s.kind = 'array' AND l.ancestor_id = s.id))
ORDER BY kind_order, c.name"""


{-| One page of the schemas a schema of the given kind may refer to through the relation,
whose names contain the text; those starting with it first (later is 0 for them, 1 for the
rest). A page starts after the (later, name) the last one ended with, so scrolling pages
through all of them. Parameters: the starts-with pattern, parent kind, relation, the
contains pattern, the parent's own name, the starts-with pattern again, then the last
page's final later and name (-1 and "" for the first page). -}
suggestSql : String
suggestSql =
    """SELECT s.name, s.kind, (s.name NOT LIKE ? ESCAPE '\\') AS later FROM schema s
JOIN allowed_reference a ON a.child_kind = s.kind AND a.parent_kind = ? AND a.relation = ?
WHERE s.name LIKE ? ESCAPE '\\' AND s.name <> ?
  AND ((s.name NOT LIKE ? ESCAPE '\\'), s.name) > (?, ?)
ORDER BY later, s.name
LIMIT """ ++ String.fromInt suggestPageSize


suggestPageSize : Int
suggestPageSize =
    50


{-| Schema names for the search box's completions: names starting with the text first -}
namesSql : String
namesSql =
    """SELECT s.name, s.kind FROM schema s
WHERE s.name LIKE ? ESCAPE '\\'
ORDER BY s.name NOT LIKE ? ESCAPE '\\', s.name
LIMIT 8"""


countSql : String -> String
countSql where_ =
    "SELECT count(*) AS n FROM schema s WHERE " ++ where_



-- The selected schema


type alias Header =
    { name : String
    , kind : String
    , description : String
    , usageTips : String
    , deprecated : Bool
    }


headerSql : String
headerSql =
    "SELECT name, kind, description, usage_tips, deprecated FROM schema WHERE name = ?"


headerDecoder : Decoder Header
headerDecoder =
    D.map5 Header
        (D.field "name" D.string)
        (D.field "kind" D.string)
        (D.field "description" D.string)
        (D.field "usage_tips" D.string)
        (flag "deprecated")


{-| A schema this one refers to, through its own references or one it inherits (via names
the schema the reference belongs to). Its value says what a document holds there: for an
element its Value's type and how many enumeration constants its Value and Unit have ("string · 11 unit
enumeration constants"), for an array what it is an array of, whose names are its items. -}
type alias Reference =
    { relation : String
    , name : String
    , kind : String
    , description : String
    , via : String
    , value : String
    , items : List String
    }


{-| An element's enumeration constant counts are those of the narrowest set in its lineage, the set with the
fewest enumeration constants, since descendants only narrow -}
referencesSql : String
referencesSql =
    """SELECT r.relation, c.name, c.kind, c.description, p.name AS via,
  CASE WHEN c.kind = 'element' THEN
    (SELECT CASE WHEN ip.is_array THEN 'array of ' ELSE '' END || COALESCE(ip.format, ip.json_type)
     FROM lineage l2 JOIN item_type_property ip ON ip.item_type_id = l2.ancestor_id
     WHERE l2.id = c.id AND ip.prop = 'Value'
     ORDER BY ip.format IS NULL, ip.is_array DESC LIMIT 1)
  END AS value_type,
  CASE WHEN c.kind = 'element' THEN
    (SELECT count(*) FROM lineage l2 JOIN enum_const o ON o.schema_id = l2.ancestor_id
     WHERE l2.id = c.id AND o.field = 'Value' GROUP BY o.schema_id ORDER BY count(*) LIMIT 1)
  END AS value_enum_consts,
  CASE WHEN c.kind = 'element' THEN
    (SELECT count(*) FROM lineage l2 JOIN enum_const o ON o.schema_id = l2.ancestor_id
     WHERE l2.id = c.id AND o.field = 'Unit' GROUP BY o.schema_id ORDER BY count(*) LIMIT 1)
  END AS unit_enum_consts,
  CASE WHEN c.kind = 'array' THEN
    (SELECT group_concat(x.name, ', ' ORDER BY x.name) FROM schema_reference r2 JOIN schema x ON x.id = r2.child_id
     WHERE r2.parent_id = c.id)
  END AS array_items,
  CASE WHEN c.kind = 'array' THEN
    (SELECT r2.relation FROM schema_reference r2 WHERE r2.parent_id = c.id LIMIT 1)
  END AS array_relation
FROM lineage l
JOIN schema p ON p.id = l.ancestor_id
JOIN schema_reference r ON r.parent_id = p.id
JOIN schema c ON c.id = r.child_id
WHERE l.id = (SELECT id FROM schema WHERE name = ?)
ORDER BY r.relation, c.name"""


referenceDecoder : Decoder Reference
referenceDecoder =
    D.map7 Reference
        (D.field "relation" D.string)
        (D.field "name" D.string)
        (D.field "kind" D.string)
        (D.field "description" D.string)
        (D.field "via" D.string)
        (D.map2 referenceValue
            (D.field "kind" D.string)
            (D.map5 (\t v u items rel -> { valueType = t, valueEnumConsts = v, unitEnumConsts = u, arrayItems = items, arrayRelation = rel })
                (D.field "value_type" (D.nullable D.string))
                (D.field "value_enum_consts" (D.nullable D.int))
                (D.field "unit_enum_consts" (D.nullable D.int))
                (D.field "array_items" (D.nullable D.string))
                (D.field "array_relation" (D.nullable D.string))
            )
        )
        (D.field "array_items" (D.nullable D.string) |> D.map (Maybe.map (String.split ", ") >> Maybe.withDefault []))


referenceValue :
    String
    -> { valueType : Maybe String, valueEnumConsts : Maybe Int, unitEnumConsts : Maybe Int, arrayItems : Maybe String, arrayRelation : Maybe String }
    -> String
referenceValue kind v =
    case kind of
        "element" ->
            [ v.valueType
            , Maybe.map (\n -> String.fromInt n ++ " enumeration constants") v.valueEnumConsts
            , Maybe.map (\n -> String.fromInt n ++ " unit enumeration constants") v.unitEnumConsts
            ]
                |> List.filterMap identity
                |> String.join " · "

        "array" ->
            "array of "
                ++ (case v.arrayRelation of
                        Just "oneOf" ->
                            "one of "

                        Just "anyOf" ->
                            "any of "

                        _ ->
                            ""
                   )
                ++ Maybe.withDefault "" v.arrayItems

        "item_type" ->
            "item type"

        _ ->
            kind


{-| One declaration of a primitive by an item type in the lineage -}
type alias Primitive =
    { source : String
    , prop : String
    , jsonType : String
    , isArray : Bool
    , format : Maybe String
    , pattern : Maybe String
    , required : Bool
    , uniqueItems : Bool
    }


primitivesSql : String
primitivesSql =
    """SELECT a.name AS source, p.prop, p.json_type, p.is_array, p.format, p.pattern, p.required, p.unique_items
FROM lineage l
JOIN schema a ON a.id = l.ancestor_id
JOIN item_type_property p ON p.item_type_id = a.id
WHERE l.id = (SELECT id FROM schema WHERE name = ?)
ORDER BY CASE p.prop WHEN 'Value' THEN 0 WHEN 'Unit' THEN 1 WHEN 'Decimals' THEN 2
  WHEN 'Precision' THEN 3 WHEN 'StartTime' THEN 4 ELSE 5 END, a.name"""


flag : String -> Decoder Bool
flag name =
    D.field name (D.map (\n -> n /= 0) D.int)


primitiveDecoder : Decoder Primitive
primitiveDecoder =
    D.map8 Primitive
        (D.field "source" D.string)
        (D.field "prop" D.string)
        (D.field "json_type" D.string)
        (flag "is_array")
        (D.field "format" (D.nullable D.string))
        (D.field "pattern" (D.nullable D.string))
        (flag "required")
        (flag "unique_items")


{-| The primitives merged over the lineage: one per prop, keeping any format or pattern,
required if any item type requires it, with every item type that declares it -}
primitives : List Primitive -> List ( Primitive, List String )
primitives rows =
    let
        merge row acc =
            case acc of
                ( p, sources ) :: rest ->
                    if p.prop == row.prop then
                        ( { p
                            | format = orElse p.format row.format
                            , pattern = orElse p.pattern row.pattern
                            , required = p.required || row.required
                            , uniqueItems = p.uniqueItems || row.uniqueItems
                          }
                        , sources ++ [ row.source ]
                        )
                            :: rest

                    else
                        ( row, [ row.source ] ) :: acc

                [] ->
                    [ ( row, [ row.source ] ) ]
    in
    List.foldl merge [] rows |> List.reverse


orElse : Maybe a -> Maybe a -> Maybe a
orElse a b =
    case a of
        Just _ ->
            a

        Nothing ->
            b


type alias EnumConst =
    { source : String
    , field : String
    , const : String
    , title : String
    , description : String
    , constraints : List EnumConstConstraint
    }


{-| What an enumeration constant requires of another primitive: a format or a pattern -}
type alias EnumConstConstraint =
    { prop : String
    , format : Maybe String
    , pattern : Maybe String
    }


{-| "Value matches ^[0-9]+$; …" -}
showConstraints : List EnumConstConstraint -> String
showConstraints cs =
    cs
        |> List.map
            (\c ->
                c.prop
                    ++ (case ( c.format, c.pattern ) of
                            ( Just f, _ ) ->
                                " format " ++ f

                            ( _, Just p ) ->
                                " matches " ++ p

                            _ ->
                                ""
                       )
            )
        |> String.join "; "


enumConstsSql : String
enumConstsSql =
    """SELECT a.name AS source, o.field, o.const, o.title, o.description,
  (SELECT json_group_array(json_object('prop', q.prop, 'format', q.format, 'pattern', q.pattern))
   FROM (SELECT * FROM enum_const_prop ORDER BY prop) q
   WHERE q.schema_id = o.schema_id AND q.field = o.field AND q.const = o.const) AS constraints
FROM lineage l
JOIN schema a ON a.id = l.ancestor_id
JOIN enum_const o ON o.schema_id = a.id
WHERE l.id = (SELECT id FROM schema WHERE name = ?)
ORDER BY o.field DESC, o.const"""


enumConstDecoder : Decoder EnumConst
enumConstDecoder =
    D.map6 EnumConst
        (D.field "source" D.string)
        (D.field "field" D.string)
        (D.field "const" D.string)
        (D.field "title" D.string)
        (D.field "description" D.string)
        (D.field "constraints" (D.string |> D.andThen (embedded (D.list constraintDecoder))))


constraintDecoder : Decoder EnumConstConstraint
constraintDecoder =
    D.map3 EnumConstConstraint
        (D.field "prop" D.string)
        (D.field "format" (D.nullable D.string))
        (D.field "pattern" (D.nullable D.string))


{-| A column that holds JSON text -}
embedded : Decoder a -> String -> Decoder a
embedded decoder json =
    case D.decodeString decoder json of
        Ok v ->
            D.succeed v

        Err e ->
            D.fail (D.errorToString e)


{-| The enumeration constants in effect for each field: the narrowest set in the lineage, which the rules
guarantee every other set contains -}
effectiveEnumerations : List EnumConst -> List ( String, List EnumConst )
effectiveEnumerations rows =
    let
        bySource : Dict ( String, String ) (List EnumConst)
        bySource =
            List.foldr (\o -> Dict.update ( o.field, o.source ) (\v -> Just (o :: Maybe.withDefault [] v))) Dict.empty rows

        fields =
            rows |> List.map .field |> unique
    in
    fields
        |> List.filterMap
            (\field ->
                Dict.toList bySource
                    |> List.filter (\( ( f, _ ), _ ) -> f == field)
                    |> List.map Tuple.second
                    |> List.sortBy List.length
                    |> List.head
                    |> Maybe.map (\values -> ( field, values ))
            )


unique : List comparable -> List comparable
unique xs =
    List.foldl (\x acc -> if List.member x acc then acc else acc ++ [ x ]) [] xs


{-| A const as people read it: strings without their JSON quotes -}
showConst : String -> String
showConst c =
    case D.decodeString D.string c of
        Ok s ->
            s

        Err _ ->
            c


type alias User =
    { relation : String
    , name : String
    , kind : String
    }


usersSql : String
usersSql =
    """SELECT r.relation, p.name, p.kind FROM schema_reference r JOIN schema p ON p.id = r.parent_id
WHERE r.child_id = (SELECT id FROM schema WHERE name = ?) ORDER BY r.relation, p.name"""


userDecoder : Decoder User
userDecoder =
    D.map3 User (D.field "relation" D.string) (D.field "name" D.string) (D.field "kind" D.string)



-- Examples


type Json
    = JObject (List ( String, Json ))
    | JArray (List Json)
    | JString String
    | JNumber Float
    | JBool Bool
    | JNull


jsonDecoder : Decoder Json
jsonDecoder =
    D.oneOf
        [ D.null JNull
        , D.map JString D.string
        , D.map JNumber D.float
        , D.map JBool D.bool
        , D.map JArray (D.list (D.lazy (\_ -> jsonDecoder)))
        , D.map JObject (D.keyValuePairs (D.lazy (\_ -> jsonDecoder)))
        ]


kindLabel : String -> String
kindLabel kind =
    if kind == "item_type" then
        "item type"

    else
        kind
