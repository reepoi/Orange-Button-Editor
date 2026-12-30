module View.Parts exposing
    ( RuledColumn
    , actionLink
    , button
    , clamped
    , closeButton
    , closeMark
    , codeWidth
    , countedHeading
    , countedSection
    , dialogError
    , disclosure
    , firstLineWhole
    , kindSuffix
    , kindTag
    , kindTitle
    , minHeightZero
    , mixedKindTag
    , mono
    , monoLine
    , oneLine
    , onKey
    , pickerView
    , primaryButton
    , quietButton
    , relationLabel
    , restOfHeight
    , rowAction
    , ruledHeader
    , ruledRow
    , ruledRows
    , ruledTable
    , schemaLink
    , section
    , smallCheck
    , smallRadio
    , smallRadioWith
    , suffixHtml
    , suggestionBox
    , thousands
    )

{-| The pieces every part of the view is built from: buttons, links, headings, tables,
kind tags and pickers.
-}

import Element exposing (..)
import Element.Background as Background
import Element.Border as Border
import Element.Events as Events
import Element.Font as Font
import Element.Input as Input
import Html
import Html.Attributes
import Html.Events
import Json.Decode as D
import Model exposing (..)
import Svg
import Svg.Attributes as SA
import Taxonomy as T exposing (kindLabel)
import View.Palette exposing (..)


relationLabel : String -> String
relationLabel relation =
    case relation of
        "properties" ->
            "Members"

        "allOf" ->
            "All of"

        "oneOf" ->
            "One of"

        "anyOf" ->
            "Any of"

        _ ->
            relation


minHeightZero : Attribute msg
minHeightZero =
    htmlAttribute (Html.Attributes.style "min-height" "0")


{-| The space left below what comes before, in a column, however tall the content: a code box
in it grows down to the bottom of the window at most, then scrolls inside itself -}
restOfHeight : List (Attribute msg)
restOfHeight =
    [ height fill, htmlAttribute (Html.Attributes.style "flex-basis" "0"), minHeightZero ]


button : List (Attribute Msg) -> Msg -> String -> Element Msg
button attrs msg label =
    Input.button
        ([ paddingXY 12 6, Border.rounded 4, Border.width 1, Border.color line, mouseOver [ Background.color hairline ] ] ++ attrs)
        { onPress = Just msg, label = text label }


{-| The × that takes a pill or chip away: grey, darkening on hover, as every × is (an
element's item types, a workspace tab). The mark says remove; it needs no colour to. -}
closeMark : String -> Msg -> Element Msg
closeMark label msg =
    Input.button [ Font.color grey, mouseOver [ Font.color ink ], htmlAttribute (Html.Attributes.attribute "aria-label" label) ]
        { onPress = Just msg, label = text "×" }


{-| A button without a border, for an action to keep out of the way (Delete beside Rename) -}
quietButton : Color -> Msg -> String -> Element Msg
quietButton color msg label =
    Input.button [ paddingXY 12 6, Border.rounded 4, Font.color color, mouseOver [ Background.color hairline ] ]
        { onPress = Just msg, label = text label }


{-| The triangle that opens and closes a list of members, and the Export menu's caret: drawn,
not a font's ▸ ▾, which most system fonts draw small and each a different size. It is filled
with the text colour (currentColor), so Font.color and mouseOver colour it. -}
disclosure : Bool -> Element msg
disclosure open =
    el [ centerY ]
        (html
            (Svg.svg [ SA.width "10", SA.height "10", SA.viewBox "0 0 10 10", Html.Attributes.attribute "aria-hidden" "true" ]
                [ Svg.polygon
                    [ SA.fill "currentColor"
                    , SA.points
                        (if open then
                            "0,2 10,2 5,8"

                         else
                            "2,0 8,5 2,10"
                        )
                    ]
                    []
                ]
            )
        )


{-| A list of one kind says it once, by its heading: a tag on every row would repeat it, so
the row names it on hover (kindTitle) -}
mixedKindTag : List ( String, String ) -> String -> Element msg
mixedKindTag rows kind =
    if List.all (\( _, k ) -> k == kind) rows then
        none

    else
        kindTag kind


{-| A schema's kind where schemas are listed, spelled out: small, grey and after the name,
so the names lead. Every list of schemas shows it so (design doc, Visual design). -}
kindTag : String -> Element msg
kindTag kind =
    el [ Font.size 12, Font.color grey ] (text (kindLabel kind))


kindTitle : String -> Attribute msg
kindTitle kind =
    htmlAttribute (Html.Attributes.title (kindLabel kind))


{-| What an object or array name ends with where schemas are listed: {} for an object, [] for
an array, as in JSON -}
kindSuffix : String -> String
kindSuffix kind =
    case kind of
        "object" ->
            "{}"

        "array" ->
            "[]"

        _ ->
            ""


{-| A kind's suffix in grey, a little apart from the name, in the system monospace fonts
(.braces in index.html), whose braces and brackets are full width in every OS -}
suffixHtml : String -> List (Html.Html msg)
suffixHtml suffix =
    if suffix == "" then
        []

    else
        [ Html.span [ Html.Attributes.class "braces", Html.Attributes.style "color" (cssColor grey), Html.Attributes.style "margin-left" "0.2em" ] [ Html.text suffix ] ]


thousands : Int -> String
thousands n =
    let
        go s =
            if String.length s <= 3 then
                s

            else
                go (String.dropRight 3 s) ++ "," ++ String.right 3 s
    in
    if n < 0 then
        "-" ++ go (String.fromInt (abs n))

    else
        go (String.fromInt n)


{-| Text wrapped and cut to so many lines, with an ellipsis; the whole text shows on hover -}
clamped : Int -> List (Attribute msg) -> String -> Element msg
clamped lines attrs s =
    el ([ width fill, alignTop, htmlAttribute (Html.Attributes.style "min-width" "0"), htmlAttribute (Html.Attributes.title s) ] ++ attrs)
        (html
            (Html.div
                [ Html.Attributes.style "display" "-webkit-box"
                , Html.Attributes.style "-webkit-line-clamp" (String.fromInt lines)
                , Html.Attributes.style "-webkit-box-orient" "vertical"
                , Html.Attributes.style "overflow" "hidden"
                , Html.Attributes.style "white-space" "normal"
                , Html.Attributes.style "line-height" "1.4"
                ]
                [ Html.text s ]
            )
        )


{-| Text cut to one line with an ellipsis; the whole text shows on hover -}
oneLine : List (Attribute msg) -> String -> Element msg
oneLine attrs s =
    el ([ width fill, htmlAttribute (Html.Attributes.style "min-width" "0"), htmlAttribute (Html.Attributes.title s) ] ++ attrs)
        (html
            (Html.div
                [ Html.Attributes.style "white-space" "nowrap"
                , Html.Attributes.style "overflow" "hidden"
                -- elm-ui's line height is tight, so the clip would cut descenders
                , Html.Attributes.style "line-height" "1.4"
                , Html.Attributes.style "text-overflow" "ellipsis"
                ]
                [ Html.text s ]
            )
        )


onKey : String -> Msg -> Attribute Msg
onKey key msg =
    htmlAttribute
        (Html.Events.on "keydown"
            (D.field "key" D.string
                |> D.andThen
                    (\k ->
                        if k == key then
                            D.succeed msg

                        else
                            D.fail "another key"
                    )
            )
        )


section : String -> List (Element Msg) -> Element Msg
section title body =
    column [ width fill, spacing 8 ] (el [ Font.semiBold, Font.size 16 ] (text title) :: body)


{-| A heading with how many things are under it: the count grey, after the title, as in
"From Device 22", so the title leads (design doc, Visual design) -}
countedHeading : String -> Int -> Element msg
countedHeading title n =
    row
        [ spacing 8
        , Font.size 16
        , htmlAttribute (Html.Attributes.attribute "role" "heading")
        , htmlAttribute (Html.Attributes.attribute "aria-label" (title ++ " " ++ String.fromInt n))
        ]
        [ el [ Font.semiBold ] (text title), el [ Font.color grey ] (text (thousands n)) ]


countedSection : String -> Int -> List (Element Msg) -> Element Msg
countedSection title n body =
    column [ width fill, spacing 8 ] (countedHeading title n :: body)


schemaLink : String -> String -> Element Msg
schemaLink q name =
    el [ pointer, Font.color linkBlue, mouseOver [ Font.color linkHover ], Events.onClick (Drill q name) ] (text name)


actionLink : Color -> Msg -> String -> Element Msg
actionLink color msg label =
    el [ pointer, Font.size 12, Font.color color, mouseOver [ Font.color linkHover ], Events.onClick msg ] (text label)


{-| An action on one row of a table, shown while the row is hovered where there is hover
(index.html), so a table of Remove links reads as the table it is -}
rowAction : Color -> Msg -> String -> Element Msg
rowAction color msg label =
    el [ htmlAttribute (Html.Attributes.class "row-action") ] (actionLink color msg label)


pickerView : Picker -> Element Msg
pickerView picker =
    column [ spacing 6, width (fill |> maximum 440), padding 12, Border.width 1, Border.color line, Border.rounded 6 ]
        [ Input.text [ paddingXY 8 6, htmlAttribute (Html.Attributes.autofocus True), onKey "Escape" ClosePicker ]
            { onChange = PickerText
            , text = picker.text
            , placeholder = Just (Input.placeholder [] (text "Type part of a name"))
            , label = Input.labelHidden "Schema"
            }
        , column (suggestionBox "picker-options" ForPicker)
            (List.map
                (\( n, k ) ->
                    row
                        [ width fill
                        , spacing 8
                        , paddingXY 4 4
                        , pointer
                        , mouseOver [ Background.color wash ]
                        , Events.onClick (PickSchema n)
                        , kindTitle k
                        ]
                        [ text n, mixedKindTag picker.suggestions k ]
                )
                picker.suggestions
            )
        , case picker.error of
            Just e ->
                paragraph [ Font.color red, Font.size 12 ] [ text e ]

            Nothing ->
                none
        , button [] ClosePicker "Cancel"
        ]


{-| A list of suggestions that scrolls inside itself and loads its next page near the end -}
suggestionBox : String -> SuggestFor -> List (Attribute Msg)
suggestionBox id for =
    [ width fill
    -- in CSS: elm-ui gives a column's children flex-basis 0px and min-height: min-content,
    -- which beats any maximum height, so the list would grow to all its rows. Its own
    -- height then, up to the maximum:
    , minHeightZero
    , htmlAttribute (Html.Attributes.style "flex" "0 0 auto")
    , htmlAttribute (Html.Attributes.style "max-height" "280px")
    , htmlAttribute (Html.Attributes.style "overflow-y" "auto")
    , htmlAttribute (Html.Attributes.id id)
    , htmlAttribute
        (Html.Events.on "scroll"
            (D.map3 Scroll
                (D.at [ "target", "scrollTop" ] D.float)
                (D.at [ "target", "scrollHeight" ] D.float)
                (D.at [ "target", "clientHeight" ] D.float)
                |> D.map (SuggestionsScrolled for)
            )
        )
    ]


smallRadio : String -> String -> List ( String, String ) -> (String -> Msg) -> Element Msg
smallRadio label selected choices onChange =
    smallRadioWith label selected choices (\_ -> False) onChange


{-| A radio row whose unavailable choices are greyed out: they stay to say what there is -}
smallRadioWith : String -> String -> List ( String, String ) -> (String -> Bool) -> (String -> Msg) -> Element Msg
smallRadioWith label selected choices disabled onChange =
    let
        dot off state =
            el
                [ width (px 13)
                , height (px 13)
                , Border.rounded 6
                , Border.width
                    (if state == Input.Selected then
                        4

                     else
                        1
                    )
                , Border.color
                    (if off then
                        faint

                     else if state == Input.Selected then
                        linkBlue

                     else
                        grey
                    )
                , Background.color white
                ]
                none

        option ( v, l ) =
            let
                off =
                    disabled v
            in
            Input.optionWith v
                (\state ->
                    row
                        ([ spacing 6 ]
                            ++ (if off then
                                    [ Font.color faint, htmlAttribute (Html.Attributes.style "cursor" "not-allowed") ]

                                else
                                    []
                               )
                        )
                        [ dot off state, text l ]
                )
    in
    Input.radioRow [ spacing 16, Font.size 12 ]
        { onChange = onChange
        , selected = Just selected
        , label = Input.labelLeft [ Font.color grey, Font.size 12, paddingEach { top = 0, right = 12, bottom = 0, left = 0 }, width (px 70) ] (text label)
        , options = List.map option choices
        }


smallCheck : String -> Bool -> (Bool -> Msg) -> Element Msg
smallCheck label checked onChange =
    Input.checkbox [ Font.size 12 ]
        { onChange = onChange, icon = Input.defaultCheckbox, checked = checked, label = Input.labelRight [] (text label) }


dialogError : Maybe String -> Element Msg
dialogError err =
    case err of
        Just e ->
            paragraph [ Font.color red ] [ text e ]

        Nothing ->
            none


primaryButton : Msg -> String -> Element Msg
primaryButton =
    button [ Background.color ink, Font.color white, Border.color ink, mouseOver [ Background.color inkSoft ] ]


{-| Closes a form sent to GitHub: Cancel, until it is sent. Then closing does not stop it. -}
closeButton : Progress -> Element Msg
closeButton progress =
    button []
        CloseDialog
        (if progress == Sending then
            "Close"

         else
            "Cancel"
        )


firstLineWhole : String -> String
firstLineWhole s =
    String.lines s |> List.head |> Maybe.withDefault ""


type alias RuledColumn a =
    { width : Length
    , label : String
    , view : a -> Element Msg
    }


{-| A table of rows ruled by hairlines, with no box: the header in small grey over a hairline, then
a row per item. Flex rows rather than elm-ui's table, whose grid tracks do not shrink, so a
cell's one-line text can end in an ellipsis. -}
ruledTable : List (RuledColumn a) -> List a -> Element Msg
ruledTable columns rows =
    column [ width fill ] [ ruledHeader columns, ruledRows columns rows ]


{-| A ruled table's header row, for a table whose rows come apart from it (Members) -}
ruledHeader : List (RuledColumn a) -> Element Msg
ruledHeader columns =
    ruledRow line [ Font.size 12, Font.color grey ] (List.map (\c -> ruledCell c { top = 0, bottom = 6, left = 0, right = 16 } (text c.label)) columns)


{-| A ruled table's rows; each is grey while hovered, as the list's are -}
ruledRows : List (RuledColumn a) -> List a -> Element Msg
ruledRows columns rows =
    column [ width fill, Font.size 14 ]
        (List.map
            (\r ->
                ruledRow hairline
                    [ htmlAttribute (Html.Attributes.class "ruled-row"), mouseOver [ Background.color wash ] ]
                    (List.map (\c -> ruledCell c { top = 5, bottom = 5, left = 0, right = 16 } (c.view r)) columns)
            )
            rows
        )


ruledCell : RuledColumn a -> { top : Int, bottom : Int, left : Int, right : Int } -> Element Msg -> Element Msg
ruledCell c pad content =
    el [ width c.width, centerY, paddingEach pad, htmlAttribute (Html.Attributes.style "min-width" "0") ] content


ruledRow : Color -> List (Attribute Msg) -> List (Element Msg) -> Element Msg
ruledRow color attrs =
    row ([ width fill, Border.widthEach { bottom = 1, top = 0, left = 0, right = 0 }, Border.color color ] ++ attrs)


mono : String -> Element msg
mono s =
    el [ Font.family [ Font.monospace ], Font.size 12 ] (text s)


monoLine : String -> Element msg
monoLine =
    oneLine [ Font.family [ Font.monospace ], Font.size 12 ]


{-| Wide enough for the longest constant, in monospace, and for the Constant header -}
codeWidth : List T.EnumConst -> Int
codeWidth values =
    values |> List.map (.const >> T.showConst >> String.length) |> List.maximum |> Maybe.withDefault 4 |> (\n -> max 72 (min 260 (n * 8 + 16)))
