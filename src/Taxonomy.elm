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
    , effectiveEnumerations
    , headerDecoder
    , kindLabel
    , jsonDecoder
    , listRowDecoder
    , enumConstDecoder
    , primitiveProps
    , showConstraints
    , pageSize
    , primitiveDecoder
    , primitives
    , problemDecoder
    , referenceDecoder
    , showConst
    , suggestPageSize
    , userDecoder
    )

{-| The rows the views read, as the core's queries give them (Query).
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


suggestPageSize : Int
suggestPageSize =
    50



-- The selected schema


type alias Header =
    { name : String
    , kind : String
    , description : String
    , usageTips : String
    , deprecated : Bool
    }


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


{-| The primitives an item type can declare, in the order they are shown: the core's
(primitive-props in core/src/taxonomy/db.cljs) -}
primitiveProps : List String
primitiveProps =
    [ "Value", "Unit", "Decimals", "Precision", "StartTime", "EndTime" ]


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
