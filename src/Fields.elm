module Fields exposing
    ( constValue
    , fieldEdit
    , fieldValue
    , firstPrimitive
    , isTime
    , parseConst
    , toProperty
    , usualPrimitive
    )

{-| The fields edited in place: what each holds, and the edit that setting it makes.
-}

import Dict
import Edit exposing (Edit)
import Json.Decode as D
import Json.Encode as E
import Model exposing (..)
import Taxonomy as T


{-| The primitive a new item type is created with. One that composes an item type has its
primitives already, and declares more on its own page. -}
firstPrimitive : NewSchema -> Maybe String
firstPrimitive d =
    if d.kind == "item_type" && List.isEmpty d.children then
        d.primitive

    else
        Nothing


{-| A free-entry enumeration constant's const, typed as its primitive is -}
parseConst : String -> String -> Result String E.Value
parseConst jsonType text =
    if text == "" then
        Err "Enter a value."

    else
        case jsonType of
            "number" ->
                String.toFloat text |> Maybe.map E.float |> Result.fromMaybe "Enter a number."

            "integer" ->
                String.toInt text |> Maybe.map E.int |> Result.fromMaybe "Enter a whole number."

            "boolean" ->
                case text of
                    "true" ->
                        Ok (E.bool True)

                    "false" ->
                        Ok (E.bool False)

                    _ ->
                        Err "Enter true or false."

            _ ->
                Ok (E.string text)


constValue : String -> E.Value
constValue c =
    D.decodeString D.value c |> Result.withDefault (E.string c)


{-| The value a field shows when no draft is open, and the edit that sets it to the text -}
fieldEdit : SchemaPage -> Field -> String -> Maybe ( String, Edit )
fieldEdit page field text =
    let
        ownEnumConst name f c =
            page.enumConsts |> List.filter (\o -> o.source == name && o.field == f && o.const == c) |> List.head
    in
    headerOf page
        |> Maybe.andThen
            (\h ->
                case field of
                    FDescription ->
                        Just ( h.description, Edit.SetDescription h.name text )

                    FUsageTips ->
                        Just ( h.usageTips, Edit.SetUsageTips h.name text )

                    FEnumConstTitle f c ->
                        ownEnumConst h.name f c
                            |> Maybe.map (\o -> ( o.title, Edit.UpsertEnumConst h.name { field = f, const = constValue c, title = text, description = o.description } ))

                    FEnumConstDescription f c ->
                        ownEnumConst h.name f c
                            |> Maybe.map (\o -> ( o.description, Edit.UpsertEnumConst h.name { field = f, const = constValue c, title = o.title, description = text } ))

                    FPattern prop ->
                        ownPrimitive page h.name prop
                            |> Maybe.map
                                (\p ->
                                    let
                                        pattern =
                                            String.trim text
                                    in
                                    ( Maybe.withDefault "" p.pattern
                                    , Edit.UpsertItemTypeProperty h.name
                                        (toProperty
                                            (if pattern == "" then
                                                { p | pattern = Nothing }

                                             else
                                                { p | pattern = Just pattern, format = Nothing }
                                            )
                                        )
                                    )
                                )

                    _ ->
                        Nothing
            )


ownPrimitive : SchemaPage -> String -> String -> Maybe T.Primitive
ownPrimitive page name prop =
    page.primitives |> List.filter (\p -> p.source == name && p.prop == prop) |> List.head


toProperty : T.Primitive -> Edit.Property
toProperty p =
    { prop = p.prop, jsonType = p.jsonType, isArray = p.isArray, format = p.format, pattern = p.pattern, uniqueItems = p.uniqueItems, required = p.required }


fieldValue : SchemaPage -> Field -> String
fieldValue page field =
    case Dict.get (fieldKey field) page.drafts of
        Just d ->
            d.text

        Nothing ->
            fieldEdit page field "" |> Maybe.map Tuple.first |> Maybe.withDefault ""


{-| StartTime and EndTime are always date-times, which a rule checks -}
isTime : String -> Bool
isTime prop =
    prop == "StartTime" || prop == "EndTime"


{-| The usual shape of a primitive nothing in the lineage declares -}
usualPrimitive : String -> T.Primitive
usualPrimitive prop =
    { source = ""
    , prop = prop
    , jsonType =
        if prop == "Decimals" || prop == "Precision" then
            "integer"

        else
            "string"
    , isArray = False
    , format =
        if isTime prop then
            Just "date-time"

        else
            Nothing
    , pattern = Nothing
    , required = prop == "Value"
    , uniqueItems = False
    }
