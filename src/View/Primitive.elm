module View.Primitive exposing (valueCard)

{-| A schema's own primitive: its value, enumeration, constraints and format.
-}

import Dict
import Edit
import Element exposing (..)
import Element.Border as Border
import Element.Font as Font
import Element.Input as Input
import Fields exposing (constValue, isTime, toProperty, usualPrimitive)
import Html.Attributes
import Model exposing (..)
import Set
import Taxonomy as T
import View.Fields exposing (Context, cellField, textField)
import View.Palette exposing (..)
import View.Parts exposing (RuledColumn, actionLink, button, codeWidth, countedHeading, dialogError, editMsg, firstLineWhole, mono, monoLine, oneLine, onKey, primaryButton, rowAction, ruledTable, schemaLink, smallCheck, smallRadio, smallRadioWith)


{-| An item type's own enumeration constants of one field, editable in place. When something in its
lineage already enumerates the field, new constants come from the narrowest inherited set,
with their titles and descriptions; only then are they compatible. Otherwise any value of
the field's type can be entered. -}
enumerationEditor : Context -> String -> String -> String -> Element Msg
enumerationEditor ctx name field jsonType =
    let
        own =
            List.filter (\o -> o.source == name && o.field == field) ctx.page.enumConsts

        inherited =
            ctx.page.enumConsts
                |> List.filter (\o -> o.source /= name && o.field == field)
                |> T.effectiveEnumerations
                |> List.head
                |> Maybe.map Tuple.second

        ownConsts =
            List.map .const own
    in
    column [ width fill, spacing 12 ]
        [ -- under the primitive's heading and its Format, the table needs no title
          if List.isEmpty own then
            el [ Font.color grey, Font.size 12 ] (text "No constants of its own yet.")

          else
            ruledTable
                [ RuledColumn (px (codeWidth own)) "Constant" (\o -> mono (T.showConst o.const))
                , RuledColumn (fillPortion 2) "Title" (\o -> cellField ctx "Title" (FEnumConstTitle field o.const))
                , RuledColumn (fillPortion 3) "Description" (\o -> cellField ctx "Description" (FEnumConstDescription field o.const))
                , RuledColumn (fillPortion 2) "Validation" (enumConstConstraints name field (constrainable ctx field))
                , RuledColumn (px 70) "" (\o -> rowAction red (editMsg (Edit.RemoveEnumConst name field (constValue o.const))) "Remove")
                ]
                own
        , case ctx.page.constraintForm of
            Just form ->
                if form.field == field && List.member form.const ownConsts then
                    Element.map InEditor (constraintFormView ctx form)

                else
                    none

            Nothing ->
                none
        , case inherited of
            Just values ->
                let
                    source =
                        List.head values |> Maybe.map .source |> Maybe.withDefault ""

                    candidates =
                        List.filter (\o -> not (List.member o.const ownConsts)) values
                in
                column [ spacing 6, width fill ]
                    [ el [ Font.color grey, Font.size 12 ] (text ("Add from " ++ source ++ ", the narrowest enumeration it inherits:"))
                    , wrappedRow [ spacing 6 ]
                        (List.map
                            (\o ->
                                button [ Font.size 12, paddingXY 6 4 ]
                                    (editMsg (Edit.UpsertEnumConst name { field = field, const = constValue o.const, title = o.title, description = o.description }))
                                    ("+ " ++ T.showConst o.const)
                            )
                            candidates
                        )
                    ]

            Nothing ->
                row [ spacing 8, width fill ]
                    [ el [ width (fillPortion 1) ] (textField ctx False ("New " ++ field) (FNewConst field))
                    , el [ width (fillPortion 2) ] (textField ctx False "Title" (FNewTitle field))
                    , el [ width (fillPortion 3) ] (textField ctx False "Description" (FNewDescription field))
                    , el [ alignBottom ] (button [] (InEditor (AddFreeEnumConst field jsonType)) "Add")
                    ]
        ]


{-| The primitives an enumeration constant of field may constrain: the item type's others that have no
format or pattern in the lineage, since the rules let only those take one per constant -}
constrainable : Context -> String -> List String
constrainable ctx field =
    T.primitives ctx.page.primitives
        |> List.map Tuple.first
        |> List.filter (\p -> p.prop /= field && p.format == Nothing && p.pattern == Nothing && p.jsonType == "string")
        |> List.map .prop


enumConstConstraints : String -> String -> List String -> T.EnumConst -> Element Msg
enumConstConstraints name field candidates o =
    let
        constrained =
            List.map .prop o.constraints

        free =
            List.filter (\p -> not (List.member p constrained)) candidates
    in
    column [ width fill, spacing 4, centerY, Font.size 12 ]
        (List.map
            (\c ->
                -- a long pattern is cut to the line, whole on hover
                row [ width fill, spacing 6 ]
                    [ monoLine (T.showConstraints [ c ])
                    , actionLink red (editMsg (Edit.RemoveEnumConstProp name field (constValue o.const) c.prop)) "Remove"
                    ]
            )
            o.constraints
            ++ (case free of
                    first :: _ ->
                        [ actionLink linkBlue (InEditor (OpenConstraint field o.const first)) "+ Validation" ]

                    [] ->
                        []
               )
        )


constraintFormView : Context -> ConstraintForm -> Element EditorMsg
constraintFormView ctx form =
    let
        constrained =
            ctx.page.enumConsts
                |> List.filter (\o -> o.field == form.field && o.const == form.const)
                |> List.concatMap (.constraints >> List.map .prop)

        candidates =
            constrainable ctx form.field |> List.filter (\p -> not (List.member p constrained))
    in
    column [ width fill, spacing 12, padding 12, Border.width 1, Border.color line, Border.rounded 6, htmlAttribute (Html.Attributes.attribute "aria-label" "New validation") ]
        [ paragraph [ Font.size 14 ] [ text ("When " ++ form.field ++ " is " ++ T.showConst form.const ++ ", require") ]
        , smallRadio "Primitive" form.prop (List.map (\p -> ( p, p )) candidates) (\p -> ConstraintFormChanged { form | prop = p })
        , smallRadio "Validation" (Maybe.withDefault "" form.format) formatChoices (\f -> ConstraintFormChanged { form | format = nonEmpty f })
        , if form.format == Nothing then
            Input.text [ paddingXY 8 6, Font.family [ Font.monospace ], onKey "Enter" SubmitConstraint ]
                { onChange = \t -> ConstraintFormChanged { form | pattern = t }
                , text = form.pattern
                , placeholder = Nothing
                , label = Input.labelAbove [ Font.color grey, Font.size 12 ] (text "Pattern")
                }

          else
            none
        , dialogError form.error
        , row [ spacing 8 ] [ button [] CancelConstraint "Cancel", primaryButton SubmitConstraint "Add validation" ]
        ]


formatChoices : List ( String, String )
formatChoices =
    [ ( "", "pattern" ), ( "date", "date" ), ( "date-time", "date-time" ) ]


nonEmpty : String -> Maybe String
nonEmpty t =
    if t == "" then
        Nothing

    else
        Just t


{-| A new declaration: what the lineage already declares, or the usual shape of the prop -}
newPrimitive : Context -> String -> T.Primitive
newPrimitive ctx prop =
    case T.primitives ctx.page.primitives |> List.map Tuple.first |> List.filter (\p -> p.prop == prop) |> List.head of
        Just p ->
            p

        Nothing ->
            usualPrimitive prop


{-| An item type's own primitives, editable in place, each with its enumeration constants under it when its
format is enumeration; what it inherits shows in the table above and is edited on the item type it
comes from. An inherited Value or Unit is listed too, saying it is declared here before it is
given an enumeration here or its enumeration is narrowed. -}
primitiveEditor : Context -> String -> Element Msg
primitiveEditor ctx name =
    let
        own =
            List.filter (\p -> p.source == name) ctx.page.primitives

        missing =
            List.filter (\prop -> not (List.member prop (List.map .prop own))) T.primitiveProps

        inheritedEnumerable =
            T.primitives ctx.page.primitives
                |> List.map Tuple.first
                |> List.filter (\p -> enumerable p.prop && not (List.member p.prop (List.map .prop own)))

        heading p note =
            row [ width fill, spacing 12 ]
                [ el [ Font.semiBold ] (text p.prop)
                , note
                ]

        others p =
            List.filter (\d -> d.prop == p.prop && d.source /= name) ctx.page.primitives

        names ds =
            List.intersperse (text " and ") (List.map (\d -> schemaLink ("in:" ++ name) d.source) ds)

        primRow p =
            let
                set q =
                    InEditor (SetPrimitive (toProperty q))

                requiredElsewhere =
                    List.filter .required (others p)
            in
            column [ width fill, spacing 8, paddingXY 0 12, Border.widthEach { top = 1, right = 0, bottom = 0, left = 0 }, Border.color line ]
                [ heading p
                    (row [ width fill, spacing 4 ]
                        [ if List.isEmpty (others p) then
                            none

                          else
                            row [ Font.color grey, Font.size 12, spacing 4 ] (text "also declared by" :: names (others p))
                        , el [ alignRight ] (actionLink red (editMsg (Edit.RemoveItemTypeProperty name p.prop)) ("Remove " ++ p.prop))
                        ]
                    )
                , if isTime p.prop then
                    if p.jsonType == "string" && not p.isArray && p.format == Just "date-time" then
                        el [ Font.color grey, Font.size 12 ] (text "Always a date-time.")

                    else
                        -- only an opened file can hold one
                        row [ Font.size 12, spacing 6 ]
                            [ text "It must be a date-time."
                            , actionLink linkBlue
                                (set { p | jsonType = "string", isArray = False, uniqueItems = False, format = Just "date-time", pattern = Nothing })
                                "Make it one"
                            ]

                  else
                    smallRadio "Type"
                        p.jsonType
                        (List.map (\t -> ( t, t )) [ "string", "number", "integer", "boolean" ])
                        (\t ->
                            if t == "string" then
                                set { p | jsonType = t }

                            else
                                set { p | jsonType = t, format = Nothing, pattern = Nothing }
                        )
                , row [ spacing 16 ]
                    [ el [ width (px 70) ] none
                    , if isTime p.prop then
                        none

                      else
                        smallCheck "Array" p.isArray (\b -> set { p | isArray = b, uniqueItems = b && p.uniqueItems })
                    , if p.isArray then
                        smallCheck "Unique items" p.uniqueItems (\b -> set { p | uniqueItems = b })

                      else
                        none
                    , smallCheck "Required" p.required (\b -> set { p | required = b })
                    , if p.required || List.isEmpty requiredElsewhere then
                        none

                      else
                        row [ Font.color grey, Font.size 12, spacing 4 ] (text "required anyway by" :: names requiredElsewhere)
                    ]
                , if isTime p.prop then
                    none

                  else
                    formatEditor ctx name p
                ]

        inheritedRow p =
            column [ width fill, spacing 8, paddingXY 0 12, Border.widthEach { top = 1, right = 0, bottom = 0, left = 0 }, Border.color line ]
                [ heading p (row [ Font.color grey, Font.size 12, spacing 4 ] [ text "from", schemaLink ("in:" ++ name) p.source ])
                , el [ Font.color grey, Font.size 12 ]
                    (text
                        ("Declare "
                            ++ p.prop
                            ++ (if hasEnumeration ctx p.prop then
                                    " here to narrow its enumeration."

                                else
                                    " here to give it an enumeration."
                               )
                        )
                    )
                ]
    in
    column [ width fill, spacing 6 ]
        [ countedHeading "Own primitives" (List.length own)
        , if List.isEmpty own then
            el [ Font.color grey, Font.size 12 ] (text "None of its own; everything above comes from the item types it composes.")

          else
            column [ width fill ] (List.map primRow own)
        , if List.isEmpty missing then
            none

          else
            wrappedRow [ spacing 6, paddingXY 0 4 ]
                (el [ Font.color grey, Font.size 12 ] (text "Declare:")
                    :: List.map
                        (\prop -> button [ Font.size 12, paddingXY 6 4 ] (InEditor (SetPrimitive (toProperty (newPrimitive ctx prop)))) ("+ " ++ prop))
                        missing
                )
        , column [ width fill ] (List.map inheritedRow inheritedEnumerable)
        ]


{-| Whether a primitive with no enumeration constant, format or pattern shows the enumeration format: as chosen
while the item type is open, else for a Unit, since units are almost always a set -}
enumerationByDefault : String -> Context -> Bool
enumerationByDefault prop ctx =
    Dict.get prop ctx.page.enumerationChosen |> Maybe.withDefault (prop == "Unit")


{-| Value and Unit may be enumerated -}
enumerable : String -> Bool
enumerable prop =
    prop == "Value" || prop == "Unit"


hasEnumeration : Context -> String -> Bool
hasEnumeration ctx prop =
    List.any (\o -> o.field == prop) ctx.page.enumConsts


{-| How a primitive's values are limited: a pattern (empty for none), a date or date-time
format, or an enumeration, which is offered as a format too. Enumeration constants, once there are any,
fix the choice until they are removed. -}
formatEditor : Context -> String -> T.Primitive -> Element Msg
formatEditor ctx name p =
    let
        enumConsts =
            List.filter (\o -> o.field == p.prop) ctx.page.enumConsts

        ownEnumConsts =
            List.filter (\o -> o.source == name) enumConsts

        isString =
            p.jsonType == "string"

        selected =
            case p.format of
                Just f ->
                    f

                Nothing ->
                    if enumerable p.prop && (not (List.isEmpty enumConsts) || (p.pattern == Nothing && enumerationByDefault p.prop ctx)) then
                        "enumeration"

                    else
                        "pattern"

        choices =
            (if isString then
                [ ( "pattern", "pattern" ), ( "date", "date" ), ( "date-time", "date-time" ) ]

             else
                [ ( "pattern", "any" ) ]
            )
                ++ (if enumerable p.prop then
                        [ ( "enumeration", "enumeration" ) ]

                    else
                        []
                   )

        choose f =
            if not (List.isEmpty enumConsts) && f /= "enumeration" then
                -- enumeration constants fix the format until they are removed
                ChooseFormat p.prop True Nothing

            else
                case f of
                    "enumeration" ->
                        ChooseFormat p.prop
                            True
                            (if p.format /= Nothing || p.pattern /= Nothing then
                                Just (toProperty { p | format = Nothing, pattern = Nothing })

                             else
                                Nothing
                            )

                    "pattern" ->
                        ChooseFormat p.prop
                            False
                            (if p.format /= Nothing then
                                Just (toProperty { p | format = Nothing })

                             else
                                Nothing
                            )

                    _ ->
                        ChooseFormat p.prop False (Just (toProperty { p | format = Just f, pattern = Nothing }))
    in
    if List.length choices <= 1 then
        none

    else
        column [ width fill, spacing 8 ]
            [ -- enumeration constants fix the format until they are removed
              smallRadioWith "Validation" selected choices (\f -> f /= "enumeration" && not (List.isEmpty enumConsts)) (InEditor << choose)
            , if selected == "pattern" && isString then
                el [ width (fill |> maximum 480) ] (textField ctx False ("Pattern of " ++ p.prop ++ " (empty for none)") (FPattern p.prop))

              else
                none
            , if selected == "enumeration" then
                column [ width fill, spacing 6 ]
                    [ if not (List.isEmpty ownEnumConsts) then
                        el [ Font.color grey, Font.size 12 ] (text "Remove its constants to choose another validation.")

                      else if not (List.isEmpty enumConsts) then
                        el [ Font.color grey, Font.size 12 ] (text "Its enumeration comes from the item types it composes, so the validation stays enumeration.")

                      else
                        none
                    , enumerationEditor ctx name p.prop p.jsonType
                    ]

              else
                none
            ]


{-| An element's or item type's value at a glance: its primitives merged over the lineage,
and the enumeration constants in effect -}
valueCard : Context -> T.Header -> Element Msg
valueCard ctx header =
    let
        name =
            header.name

        prims =
            T.primitives ctx.page.primitives

        enumConsts =
            T.effectiveEnumerations ctx.page.enumConsts

    in
    column [ width fill, spacing 32 ]
        [ -- the same line in Edit mode: the editor below has each primitive's own part
          valueSummary header ctx.page.primitives prims enumConsts
        , if ctx.editing && header.kind == "item_type" then
            primitiveEditor ctx name

          else
            column [ width fill, spacing 32 ] (List.map (enumerationTable header) enumConsts)
        ]


{-| The value in one line, a part per primitive: "Value string, required · Unit one of 11
constants". An item type says where a primitive comes from when another item type declares it;
an element's item types are in its header already. -}
valueSummary : T.Header -> List T.Primitive -> List ( T.Primitive, List String ) -> List ( String, List T.EnumConst ) -> Element Msg
valueSummary header declared prims enumConsts =
    let
        links names =
            List.intersperse (el [ Font.color grey ] (text " and ")) (List.map (schemaLink ("in:" ++ header.name)) names)

        part ( p, sources ) =
            let
                enumConstCount =
                    enumConsts |> List.filter (\( f, _ ) -> f == p.prop) |> List.head |> Maybe.map (Tuple.second >> List.length)

                shape =
                    case enumConstCount of
                        Just n ->
                            [ text
                                ((if p.isArray then
                                    "any of "

                                  else
                                    "one of "
                                 )
                                    ++ String.fromInt n
                                    ++ " constants"
                                )
                            ]

                        Nothing ->
                            [ text
                                ((if p.isArray then
                                    "array of "

                                  else
                                    ""
                                 )
                                    ++ Maybe.withDefault p.jsonType p.format
                                )
                            ]
                                ++ (case p.pattern of
                                        Just pat ->
                                            [ text " matching ", el [ Font.family [ Font.monospace ], Font.size 12 ] (text pat) ]

                                        Nothing ->
                                            []
                                   )

                itemType =
                    header.kind == "item_type"

                -- an item type says which item types require it, when it does not itself
                requiredBy =
                    declared |> List.filter (\d -> d.prop == p.prop && d.required) |> List.map .source

                required =
                    if not p.required then
                        []

                    else if itemType && not (List.member header.name requiredBy) then
                        el [ Font.color grey ] (text ", required by ") :: links requiredBy

                    else
                        [ text ", required" ]

                -- and where a primitive it does not declare comes from
                from =
                    if itemType && not (List.member header.name sources) then
                        el [ Font.color grey ] (text " from ") :: links sources

                    else
                        []
            in
            el [ Font.semiBold ] (text p.prop)
                :: text " "
                :: shape
                ++ (if p.uniqueItems then
                        [ text ", unique" ]

                    else
                        []
                   )
                ++ required
                ++ from
    in
    if List.isEmpty prims then
        el [ Font.color grey ] (text "No primitives.")

    else
        paragraph [ Font.size 16, spacing 8 ]
            (prims
                |> List.map part
                |> List.intersperse [ el [ Font.color faint, paddingXY 12 0 ] (text "·") ]
                |> List.concat
            )


{-| An enumeration as a table of one-line rows: code, title, description and what the constant
requires of another primitive. An item type says which item type the set comes from when it
is not its own. -}
enumerationTable : T.Header -> ( String, List T.EnumConst ) -> Element Msg
enumerationTable header ( field, values ) =
    let
        source =
            List.head values |> Maybe.map .source |> Maybe.withDefault ""

        columns =
            [ RuledColumn (px (codeWidth values)) "Constant" (\o -> mono (T.showConst o.const)) ]
                ++ [ RuledColumn (fillPortion 3) "Title" (\o -> oneLine [] o.title) ]
                ++ (if List.any (\o -> o.description /= "") values then
                        [ RuledColumn (fillPortion 5) "Description" (\o -> oneLine [ Font.color grey ] (firstLineWhole o.description)) ]

                    else
                        []
                   )
                ++ (case constrainedProps of
                        [] ->
                            []

                        [ prop ] ->
                            -- one primitive constrained: it names the column, and cells hold only the format or pattern
                            [ RuledColumn (fillPortion 2) prop (\o -> monoLine (List.map constraintText o.constraints |> String.join "; ")) ]

                        _ ->
                            [ RuledColumn (fillPortion 2) "Validation" (\o -> monoLine (T.showConstraints o.constraints)) ]
                   )

        constrainedProps =
            values |> List.concatMap (.constraints >> List.map .prop) |> Set.fromList |> Set.toList

        constraintText c =
            case ( c.format, c.pattern ) of
                ( Just f, _ ) ->
                    "format " ++ f

                ( _, Just pat ) ->
                    "matches " ++ pat

                _ ->
                    ""
    in
    column [ width fill, spacing 12 ]
        [ row [ spacing 8, Font.size 16 ]
            [ el [ Font.semiBold ] (text (field ++ " enumeration"))
            , el [ Font.color grey ] (text (String.fromInt (List.length values)))
            , if header.kind == "item_type" && source /= header.name then
                row [ Font.color grey, Font.size 12, spacing 4 ] [ text "from", schemaLink ("in:" ++ header.name) source ]

              else
                none
            ]
        , ruledTable columns values
        ]
