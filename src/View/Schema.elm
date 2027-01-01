module View.Schema exposing (details, headerView, itemsAreChoice, origin, tabBar, usedByView)

{-| A schema's page: its header, what it is made of, and what uses it.
-}

import Dict
import Edit exposing (Relation(..))
import Element exposing (..)
import Element.Border as Border
import Element.Events as Events
import Element.Font as Font
import Element.Input as Input
import Html
import Html.Attributes
import Html.Events
import Model exposing (..)
import Route exposing (SchemaTab(..), Source(..))
import Set
import Taxonomy as T exposing (kindLabel)
import View.Fields exposing (Context, inPlaceField)
import View.Palette exposing (..)
import View.Parts exposing (RuledColumn, actionLink, button, countedHeading, disclosure, editMsg, firstLineWhole, kindSuffix, kindTag, minHeightZero, oneLine, pickerView, quietButton, relationLabel, restOfHeight, rowAction, ruledHeader, ruledRows, schemaLink, section, suffixHtml)
import View.Primitive exposing (valueCard)


origin : Source -> SavedState -> List (Element Msg)
origin source saved =
        [ case ( source, saved.origin ) of
            ( GitHub g, Just o ) ->
                text (" Opened from " ++ o.path ++ " in " ++ g.owner ++ "/" ++ g.repo ++ " at " ++ g.ref ++ " (" ++ String.left 7 o.commit ++ ").")

            ( Pull g, Just o ) ->
                text
                    (" Opened from "
                        ++ o.path
                        ++ " in "
                        ++ g.owner
                        ++ "/"
                        ++ g.repo
                        ++ " at pull request #"
                        ++ String.fromInt g.number
                        ++ " ("
                        ++ String.left 7 o.commit
                        ++ ")."
                        ++ (if saved.baseUnreadable then
                                " Its base holds no taxonomy the editor reads, so changes are counted from here."

                            else
                                " Changes are counted from where its branch left the base."
                           )
                    )

            _ ->
                none
        ]


headerView : Context -> Workspace -> T.Header -> Element Msg
headerView ctx ws header =
    column [ width fill, spacing 12 ]
        [ row [ spacing 12, width fill ]
            [ el [ Font.size 24, Font.semiBold ] (text header.name)
            , kindLine ctx header
            , if header.deprecated then
                deprecatedTag

              else
                none
            , if ctx.editing then
                row [ alignRight, spacing 12 ]
                    [ Input.checkbox [ Font.size 14 ]
                        { onChange = \b -> editMsg (Edit.SetDeprecated header.name b)
                        , icon = Input.defaultCheckbox
                        , checked = header.deprecated
                        , label = Input.labelRight [] (text "Deprecated")
                        }
                    , button [] (InDialog OpenRename) "Rename…"
                    , quietButton red (InDialog OpenDelete) "Delete…"
                    ]

              else
                none
            ]
        , if ctx.editing && header.kind == "element" then
            adder ctx header AllOf "Add an item type"

          else
            none
        , if ctx.editing then
            -- out by the box's border and padding, so the text stays where it is read
            column [ width fill, spacing 6, moveLeft 7 ]
                [ inPlaceField ctx "Description" "Add a description" [] FDescription
                , inPlaceField ctx "Usage tips" "Add usage tips" [] FUsageTips
                ]

          else
            column [ width fill, spacing 12 ]
                [ if header.description == "" then
                    -- the warning, said once, where the description would be
                    el [ Font.color amber ] (text "No description.")

                  else
                    paragraph [] [ text header.description ]
                , if header.usageTips == "" then
                    none

                  else
                    paragraph [ Font.color grey ] [ el [ Font.semiBold ] (text "Usage tips: "), text header.usageTips ]
                ]
        , column [ spacing 4 ]
            (Dict.get header.name ws.problems
                |> Maybe.withDefault []
                -- said where the description would be, or by the empty field's prompt
                |> List.filter (\x -> x.detail /= "has no description")
                |> List.map
                    (\x ->
                        paragraph
                            [ Font.size 12
                            , Font.color
                                (if x.severity == "hard" then
                                    red

                                 else
                                    amber
                                )
                            ]
                            [ text
                                ((if x.severity == "hard" then
                                    "Problem: "

                                  else
                                    "Warning: "
                                 )
                                    ++ x.detail
                                )
                            ]
                    )
            )
        ]


{-| The schema's kind in muted text beside its name; an element's item types follow it, so
they are shown once (design doc, Visual design). Editing, each item type has a remove
button, and the adder under the title row adds one. -}
kindLine : Context -> T.Header -> Element Msg
kindLine ctx header =
    let
        itemTypes =
            if header.kind == "element" then
                List.filter (\r -> r.relation == "allOf") ctx.page.references

            else
                []

        itemType r =
            row [ spacing 2 ]
                [ mutedLink ("in:" ++ header.name) r.name
                , if ctx.editing then
                    Input.button
                        [ Font.color grey
                        , mouseOver [ Font.color ink ]
                        , paddingXY 4 0
                        , htmlAttribute (Html.Attributes.attribute "aria-label" ("Remove " ++ r.name))
                        , htmlAttribute (Html.Attributes.title ("Remove " ++ r.name))
                        ]
                        { onPress =
                            Just
                                (editMsg
                                    (Edit.RemoveReference { parent = header.name, relation = AllOf, child = r.name })
                                )
                        , label = text "×"
                        }

                  else
                    none
                ]
    in
    row [ Font.size 12, Font.color grey, spacing 6 ]
        (text (kindLabel header.kind)
            :: (if List.isEmpty itemTypes then
                    []

                else
                    text "·" :: List.intersperse (text "+") (List.map itemType itemTypes)
               )
        )


{-| A link that reads as text until hovered: for links that sit in muted lines and in
tables where every cell links -}
mutedLink : String -> String -> Element Msg
mutedLink q name =
    el [ pointer, mouseOver [ Font.color linkBlue ], Events.onClick (Drill q name) ] (text name)


deprecatedTag : Element msg
deprecatedTag =
    el [ Font.size 12, paddingXY 6 2, Border.width 1, Border.rounded 4, Border.color grey, Font.color grey ]
        (text "deprecated")


tabBar : { canEdit : Bool, editing : Bool } -> SchemaTab -> Element Msg
tabBar { canEdit, editing } current =
    row [ spacing 4, width fill, Border.widthEach { bottom = 1, top = 0, left = 0, right = 0 }, Border.color line ]
        (List.map
            (\( tab, label ) ->
                el
                    [ paddingXY 12 8
                    , pointer
                    , Events.onClick (SetTab tab)
                    , Border.widthEach
                        { bottom =
                            if tab == current then
                                2

                            else
                                0
                        , top = 0
                        , left = 0
                        , right = 0
                        }
                    , Border.color orange
                    , if tab == current then
                        Font.semiBold

                      else
                        Font.regular
                    ]
                    (text label)
            )
            [ ( Details, "Details" ), ( UsedBy, "Used by" ), ( Example, "Example" ), ( OpenApi, "OpenAPI" ) ]
            ++ [ if canEdit then
                    el [ alignRight, paddingXY 0 4 ]
                        (button
                            []
                            (InEditor ToggleEditing)
                            (if editing then
                                "Done"

                             else
                                "Edit"
                            )
                        )

                 else
                    none
               ]
        )


{-| Remove for a reference of the schema's own; an inherited one is edited on the schema it
comes from -}
referenceAction : T.Header -> T.Reference -> Element Msg
referenceAction header r =
    if r.via == header.name then
        rowAction red
            (editMsg
                (Edit.RemoveReference
                    { parent = header.name
                    , relation = Edit.relationFromString r.relation |> Maybe.withDefault AllOf
                    , child = r.name
                    }
                )
            )
            "Remove"

    else
        -- an inherited one is edited where it comes from, which its "From" heading links to
        none


{-| How an array's items are chosen: one schema, or all, one or any of several. One schema
is offered only while there is at most one. -}
itemsAreChoice : Int -> Relation -> (Relation -> msg) -> Element msg
itemsAreChoice count current onChange =
    Input.radioRow [ spacing 16 ]
        { onChange = onChange
        , selected = Just current
        , label = Input.labelAbove [ Font.color grey, Font.size 12, paddingXY 0 4 ] (text "Items are")
        , options =
            [ Input.option AllOf
                (text
                    (if count <= 1 then
                        "one schema"

                     else
                        "all of"
                    )
                )
            , Input.option OneOf (text "one of")
            , Input.option AnyOf (text "any of")
            ]
        }


{-| An object's variants: a value of it is also one (oneOf) or at least one (anyOf) of these
objects, its own and those it inherits. Editing, it gets more of its relation, or switches
between the two; with none of its own, either can start the list. -}
variantsSection : Context -> T.Header -> List T.Reference -> List T.Reference -> (List T.Reference -> Element Msg) -> Element Msg
variantsSection ctx header own inherited refList =
    let
        ownRelation =
            List.head own |> Maybe.andThen (.relation >> Edit.relationFromString)

        hint relation =
            el [ Font.color grey, Font.size 12 ]
                (text
                    (if relation == "oneOf" then
                        "A value is also exactly one of these objects"

                     else
                        "A value is also at least one of these objects"
                    )
                )

        lists =
            [ "oneOf", "anyOf" ]
                |> List.filterMap
                    (\relation ->
                        case List.filter (\r -> r.relation == relation) (own ++ inherited) of
                            [] ->
                                Nothing

                            rs ->
                                Just (column [ spacing 8 ] [ hint relation, refList (List.sortBy .name rs) ])
                    )

        title =
            case List.map .relation (own ++ inherited) |> List.head of
                Just relation ->
                    "Variants: " ++ String.toLower (relationLabel relation)

                Nothing ->
                    "Variants"
    in
    if List.isEmpty lists && not ctx.editing then
        none

    else
        section title
            (lists
                ++ (if not ctx.editing then
                        []

                    else
                        case ownRelation of
                            Just relation ->
                                let
                                    other =
                                        if relation == OneOf then
                                            AnyOf

                                        else
                                            OneOf
                                in
                                [ adder ctx header relation "Add a variant"
                                , actionLink linkBlue
                                    (editMsg (Edit.SetRelation { parent = header.name, from = relation, to = other }))
                                    ("Make it " ++ String.toLower (relationLabel (Edit.relationToString other)))
                                ]

                            Nothing ->
                                [ adder ctx header OneOf "Add a variant: one of"
                                , adder ctx header AnyOf "Add a variant: any of"
                                ]
                   )
            )


{-| Adding a reference: a link that opens a picker offering only allowed kinds -}
adder : Context -> T.Header -> Relation -> String -> Element Msg
adder ctx header relation label =
    if not ctx.editing then
        none

    else
        case ctx.page.picker of
            Just picker ->
                if picker.relation == relation then
                    Element.map InEditor (pickerView picker)

                else
                    actionLink linkBlue (InEditor (OpenPicker relation)) ("+ " ++ label)

            Nothing ->
                actionLink linkBlue (InEditor (OpenPicker relation)) ("+ " ++ label)


details : Context -> T.Header -> Element Msg
details ctx header =
    let
        refs =
            ctx.page.references

        own relation =
            List.filter (\r -> r.relation == relation && r.via == header.name) refs

        inherited relation =
            List.filter (\r -> r.relation == relation && r.via /= header.name) refs

        drillQ =
            "in:" ++ header.name

        refList rs =
            column [ spacing 6 ]
                (List.map
                    (\r ->
                        row [ spacing 8 ]
                            [ schemaLink drillQ r.name
                            , kindTag r.kind
                            , if r.via /= header.name then
                                el [ Font.color grey, Font.size 12 ] (text ("through " ++ r.via))

                              else
                                none
                            , if ctx.editing then
                                referenceAction header r

                              else
                                none
                            ]
                    )
                    rs
                )
    in
    column
        (width fill
            :: spacing 24
            :: (if header.kind == "object" then
                    -- Members takes what is left of the window and scrolls inside it
                    restOfHeight

                else
                    []
               )
        )
        (case header.kind of
            "element" ->
                -- its item types are in the header's kind line
                [ valueCard ctx header ]

            "item_type" ->
                [ valueCard ctx header
                , if List.isEmpty (refs |> List.filter (\r -> r.relation == "allOf")) && not ctx.editing then
                    none

                  else
                    section "Composes" [ refList (own "allOf" ++ inherited "allOf"), adder ctx header AllOf "Compose an item type" ]
                ]

            "object" ->
                [ let
                    parents =
                        own "allOf" ++ inherited "allOf"

                    shown =
                        parents
                  in
                  if List.isEmpty shown then
                    if ctx.editing then
                        adder ctx header AllOf "Inherit from an object"

                    else
                        none

                  else
                    section "All of" [ refList shown, adder ctx header AllOf "Inherit from an object" ]
                , column [ width fill, spacing 8, htmlAttribute (Html.Attributes.style "flex" "0 1 auto"), minHeightZero ]
                    [ countedHeading "Members" (List.length (own "properties" ++ inherited "properties"))
                    , membersTable ctx header (adder ctx header Properties "Add a member") (own "properties" ++ inherited "properties")
                    ]
                , variantsSection ctx header (own "oneOf" ++ own "anyOf") (inherited "oneOf" ++ inherited "anyOf") refList
                ]

            _ ->
                let
                    used =
                        [ "allOf", "oneOf", "anyOf" ] |> List.filter (\r -> not (List.isEmpty (own r)))

                    addRelation =
                        used |> List.head |> Maybe.andThen Edit.relationFromString |> Maybe.withDefault AllOf

                    count =
                        List.length (own (Edit.relationToString addRelation))
                in
                [ if ctx.editing then
                    itemsAreChoice count
                        addRelation
                        (\to -> editMsg (Edit.SetRelation { parent = header.name, from = addRelation, to = to }))

                  else
                    none
                , column [ spacing 16 ]
                    (List.map
                        (\relation ->
                            -- one line, as an element's value is: "Array of Device obj"
                            row [ spacing 12, Font.size 16 ]
                                [ el [ Font.semiBold, alignTop ]
                                    (text
                                        (if relation == "allOf" && count <= 1 then
                                            "Array of"

                                         else
                                            "Array of " ++ String.toLower (relationLabel relation)
                                        )
                                    )
                                , el [ alignTop ] (refList (own relation))
                                ]
                        )
                        used
                    )
                , adder ctx header addRelation "Add"
                ]
        )


{-| An object's members, one line each, its own and those it inherits together: elements,
then objects, then arrays, each by name. The name links and reads as text until hovered,
with {} after an object's and [] after an array's; an inherited member names the object it
comes from in grey. The value says what a document holds there ("string · 11 unit enumeration constants",
"array of Warranty"). In Edit mode its own have a remove action, and the adder is last. -}
membersTable : Context -> T.Header -> Element Msg -> List T.Reference -> Element Msg
membersTable ctx header addMember members =
    let
        name =
            header.name

        ordered =
            List.sortBy (\r -> ( kindOrder r.kind, r.name )) members

        -- the name gives way to "from …", cut with an ellipsis, whole on hover
        nameCell r =
            el [ width fill, htmlAttribute (Html.Attributes.style "min-width" "0"), htmlAttribute (Html.Attributes.title (r.name ++ kindSuffix r.kind)) ]
                (html
                    (Html.div [ Html.Attributes.style "display" "flex", Html.Attributes.style "gap" "8px", Html.Attributes.style "align-items" "baseline", Html.Attributes.style "line-height" "1.4" ]
                        (Html.span
                            [ Html.Attributes.class "member-ref"
                            , Html.Attributes.style "cursor" "pointer"
                            , Html.Attributes.style "white-space" "nowrap"
                            , Html.Attributes.style "overflow" "hidden"
                            , Html.Attributes.style "text-overflow" "ellipsis"
                            , Html.Attributes.style "min-width" "0"
                            , Html.Events.onClick (Drill ("in:" ++ name) r.name)
                            ]
                            (Html.span [] [ Html.text r.name ]
                                :: (if kindSuffix r.kind == "" then
                                        []

                                    else
                                        suffixHtml (kindSuffix r.kind)
                                   )
                            )
                            :: (if r.via /= name then
                                    [ Html.span [ Html.Attributes.style "flex" "none", Html.Attributes.style "font-size" "12px", Html.Attributes.style "color" (cssColor grey) ]
                                        [ Html.text "from "
                                        , Html.span
                                            [ Html.Attributes.style "cursor" "pointer"
                                            , Html.Attributes.style "color" (cssColor linkBlue)
                                            , Html.Events.onClick (Drill ("in:" ++ name) r.via)
                                            ]
                                            [ Html.text r.via ]
                                        ]
                                    ]

                                else
                                    []
                               )
                        )
                    )
                )

        columns =
            [ RuledColumn (fillPortion 4) "Name" nameCell
            , RuledColumn (fillPortion 3) "Value" (memberValue name)
            , RuledColumn (fillPortion 5) "Description" (\r -> oneLine [ Font.color grey ] (firstLineWhole r.description))
            ]
                ++ (if ctx.editing then
                        [ RuledColumn (px 110)
                            ""
                            (\r ->
                                if r.via == name then
                                    referenceAction header r

                                else
                                    none
                            )
                        ]

                    else
                        []
                   )
    in
    -- the header stays; the rows scroll under it, so the table fits the window
    column [ width fill, htmlAttribute (Html.Attributes.style "flex" "0 1 auto"), minHeightZero ]
        [ ruledHeader columns
        , column
            [ width fill
            , spacing 8
            , paddingEach { top = 0, bottom = 12, left = 0, right = 0 }
            , htmlAttribute (Html.Attributes.id "members-rows")
            , htmlAttribute (Html.Attributes.style "overflow-y" "auto")
            , htmlAttribute (Html.Attributes.style "flex" "0 1 auto")
            , minHeightZero
            ]
            (if List.isEmpty ordered then
                [ addMember ]

             else
                [ ruledRows columns ordered, addMember ]
            )
        ]


{-| Elements, then objects, then arrays: how members are ordered wherever they are listed -}
kindOrder : String -> Int
kindOrder kind =
    case kind of
        "element" ->
            0

        "object" ->
            1

        "array" ->
            2

        _ ->
            3


{-| A member's value on one line: an element's in ink; the kind words of the others in grey,
with the names of an array's items in ink, opening the item as the member's name opens the
member, so what is ink can be read or followed and what is grey only says the kind -}
memberValue : String -> T.Reference -> Element Msg
memberValue name r =
    if List.isEmpty r.items then
        oneLine
            (if r.kind == "element" then
                []

             else
                [ Font.color grey ]
            )
            r.value

    else
        let
            prefix =
                String.dropRight (String.length (String.join ", " r.items)) r.value

            item i =
                Html.span
                    [ Html.Attributes.class "member-ref"
                    , Html.Attributes.style "cursor" "pointer"
                    , Html.Attributes.style "color" (cssColor ink)
                    , Html.Events.onClick (Drill ("in:" ++ name) i)
                    ]
                    [ Html.text i ]
        in
        el [ width fill, htmlAttribute (Html.Attributes.style "min-width" "0"), htmlAttribute (Html.Attributes.title r.value) ]
            (html
                (Html.div
                    [ Html.Attributes.style "white-space" "nowrap"
                    , Html.Attributes.style "overflow" "hidden"
                    , Html.Attributes.style "line-height" "1.4"
                    , Html.Attributes.style "text-overflow" "ellipsis"
                    , Html.Attributes.style "color" (cssColor grey)
                    ]
                    (Html.text prefix :: List.intersperse (Html.text ", ") (List.map item r.items))
                )
            )


{-| The primitives merged over an item type's lineage, while editing it: what each is, and
the item types that declare it, where an inherited one is edited -}
usedByView : SchemaPage -> Element Msg
usedByView page =
    column [ width fill, spacing 12 ]
        [ row [ spacing 6, Font.size 12 ]
            [ el [ pointer, Font.color linkBlue, mouseOver [ Font.color linkHover ], Events.onClick (Drill ("contains*:" ++ page.name) page.name) ]
                (text ("List every schema that contains " ++ page.name ++ ", at any depth"))
            ]
        , case Dict.get page.name page.usedBy.users of
            Just [] ->
                el [ Font.color grey ] (text "No schema uses this one.")

            _ ->
                usersTree page.usedBy page.name
        ]


usersTree : UsedByState -> String -> Element Msg
usersTree usedBy name =
    case Dict.get name usedBy.users of
        Nothing ->
            el [ Font.color grey ] (text "Loading…")

        Just users ->
            column [ spacing 6 ]
                (List.map
                    (\u ->
                        let
                            open =
                                Set.member u.name usedBy.open
                        in
                        column [ spacing 6 ]
                            [ row [ spacing 8 ]
                                [ el [ pointer, width (px 14), Font.color grey, Events.onClick (ToggleUsers u.name) ]
                                    (disclosure open)
                                , schemaLink ("contains:" ++ name) u.name
                                , el [ Font.color grey, Font.size 12 ] (text (relationLabel u.relation))
                                , kindTag u.kind
                                ]
                            , if open then
                                case Dict.get u.name usedBy.users of
                                    Just [] ->
                                        el [ paddingEach { left = 24, top = 0, right = 0, bottom = 0 }, Font.color grey, Font.size 12 ] (text "used by no other schema")

                                    _ ->
                                        el [ paddingEach { left = 24, top = 0, right = 0, bottom = 0 } ] (usersTree usedBy u.name)

                              else
                                none
                            ]
                    )
                    users
                )
