module View.Code exposing (definitionView, exampleView)

{-| The Example and OpenAPI tabs, and the code boxes they show.
-}

import Dict exposing (Dict)
import Element exposing (..)
import Element.Background as Background
import Element.Border as Border
import Element.Events as Events
import Element.Font as Font
import Element.Input as Input
import Html
import Html.Attributes
import Html.Events
import Json.Encode as E
import Model exposing (..)
import Request
import Set exposing (Set)
import Taxonomy as T
import View.Palette exposing (..)
import View.Parts exposing (button, minHeightZero, restOfHeight)


exampleView : SchemaPage -> Element Msg
exampleView page =
    let
        example =
            page.example
    in
    column (width fill :: spacing 12 :: restOfHeight)
        [ wrappedRow [ spacing 12 ]
            [ -- where the OpenAPI tab has it
              button [] (Deliver Request.Download) "Download"
            , button [] Shuffle "Regenerate"
            , if Dict.isEmpty example.collapsed then
                none

              else
                -- what it does, not the level it reaches: that is for its tooltip
                button [ htmlAttribute (Html.Attributes.title ("Opens level " ++ String.fromInt (example.depth + 1))) ] OpenLevel "Open one more level"
            ]
        , case ( example.error, example.value ) of
            ( Just err, _ ) ->
                paragraph [ Font.color red ] [ text err ]

            ( Nothing, Just value ) ->
                codeBox "example" (Deliver Request.ToClipboard) "Copy the whole example" <|
                    column [ Font.family [ Font.monospace ], Font.size 12, spacing 2 ]
                        (jsonLines example.collapsed 0 [] Nothing ( page.name, False ) value True)

            ( Nothing, Nothing ) ->
                el [ Font.color grey ] (text "Generating…")
        ]


definitionView : DefinitionState -> Element Msg
definitionView definition =
    column (width fill :: spacing 12 :: restOfHeight)
        [ row [ spacing 12, width fill ]
            [ button [] (DeliverDefinition Request.Download) "Download"

            -- the gist on one line; the rest on hover
            , el
                [ Font.size 12
                , Font.color grey
                , htmlAttribute (Html.Attributes.title "With each element it uses resolved: its item types merged. A comment names an element where its name would be lost, and where a primitive or an enumeration comes from.")
                ]
                (text "As the file writes it, with item types merged")
            ]
        , case ( definition.error, definition.lines ) of
            ( Just err, _ ) ->
                paragraph [ Font.color red ] [ text err ]

            ( Nothing, [] ) ->
                el [ Font.color grey ] (text "Resolving…")

            ( Nothing, lines ) ->
                codeBox "definition" (DeliverDefinition Request.ToClipboard) "Copy the whole definition" <|
                    -- plain HTML: thousands of lines, each wrapping under its own indent
                    html
                        (Html.div
                            [ Html.Attributes.id "definition"
                            , Html.Attributes.style "font-family" "monospace"
                            , Html.Attributes.style "font-size" "12px"
                            , Html.Attributes.style "line-height" "1.45"
                            , Html.Attributes.style "color" (cssColor ink)
                            ]
                            (yamlLines definition.unfolded lines)
                        )
        ]


{-| A box like the ones GitHub renders for code blocks: a grey panel as tall as its code, down
to the bottom of the window at most, then scrolling inside itself, with a copy button in its
corner, which stays there while the code scrolls -}
codeBox : String -> Msg -> String -> Element Msg -> Element Msg
codeBox id copy copyTitle content =
    el
        [ width fill
        , Background.color wash
        , Border.rounded 6
        , Border.width 1
        , Border.color lineStrong
        , inFront (el [ alignRight, alignTop, padding 8 ] (copyButton copy copyTitle))
        , htmlAttribute (Html.Attributes.style "flex" "0 1 auto")
        , minHeightZero
        ]
        (el
            [ width fill
            , paddingEach { top = 16, bottom = 16, left = 16, right = 48 }
            , htmlAttribute (Html.Attributes.id (id ++ "-box"))
            , htmlAttribute (Html.Attributes.style "overflow" "auto")
            , htmlAttribute (Html.Attributes.style "flex" "0 1 auto")
            , minHeightZero
            ]
            content
        )


copyButton : Msg -> String -> Element Msg
copyButton msg title =
    Input.button
        [ width (px 30)
        , height (px 30)
        , Border.rounded 6
        , Border.width 1
        , Border.color lineStrong
        , Background.color wash
        , mouseOver [ Background.color hairline ]
        , htmlAttribute (Html.Attributes.title title)
        , htmlAttribute (Html.Attributes.attribute "aria-label" "Copy")
        ]
        { onPress = Just msg, label = el [ centerX, centerY ] copyIcon }


{-| Two overlapping pages, drawn with borders -}
copyIcon : Element msg
copyIcon =
    let
        page =
            el [ width (px 9), height (px 10), Border.width 1, Border.rounded 2, Border.color grey ] none
    in
    el
        [ width (px 14)
        , height (px 15)
        , inFront page
        , inFront (el [ moveRight 4, moveDown 4, Background.color wash, Border.rounded 2 ] page)
        ]
        none


openApiKeywords : List String
openApiKeywords =
    [ "$ref", "type", "description", "deprecated", "properties", "items", "required", "oneOf", "anyOf", "allOf", "const", "title", "format", "pattern", "uniqueItems", "x-ob-usage-tips" ]


{-| The YAML lines, highlighted. A block scalar's lines (deeper than the key whose value
ends in | or >) are all string. -}
yamlLines : Set Int -> List DefinitionLine -> List (Html.Html Msg)
yamlLines unfolded lines =
    let
        step { code, comment, link } ( block, acc ) =
            let
                body =
                    String.trimLeft code

                indent =
                    String.length code - String.length body

                inBlock =
                    case block of
                        Just i ->
                            indent > i || body == ""

                        Nothing ->
                            False

                opensBlock =
                    List.any (\h -> String.endsWith (": " ++ h) body || String.endsWith ("- " ++ h) body) [ "|", "|-", "|+", ">", ">-", ">+" ]
            in
            ( if inBlock then
                block

              else if opensBlock then
                Just indent

              else
                Nothing
            , foldable (List.length acc)
                body
                (yamlLine indent
                    (if inBlock then
                        [ span stringColor body ]

                     else
                        yamlTokens link body
                    )
                    comment
                )
                :: acc
            )

        -- a description longer than a line is folded to one, with an ellipsis; a click
        -- opens it, and another folds it again
        foldable i body lineOf =
            if String.startsWith "description: " body && String.length body > 100 then
                let
                    open =
                        Set.member i unfolded
                in
                lineOf
                    ([ Html.Attributes.style "cursor" "pointer"
                     , Html.Attributes.title
                        (if open then
                            "Fold"

                         else
                            "Show all"
                        )
                     , Html.Events.onClick (ToggleFold i)
                     ]
                        ++ (if open then
                                []

                            else
                                [ Html.Attributes.style "display" "-webkit-box"
                                , Html.Attributes.style "-webkit-line-clamp" "1"
                                , Html.Attributes.style "-webkit-box-orient" "vertical"
                                , Html.Attributes.style "overflow" "hidden"
                                ]
                           )
                    )

            else
                lineOf []
    in
    List.foldl step ( Nothing, [] ) lines |> Tuple.second |> List.reverse


span : Color -> String -> Html.Html msg
span color s =
    Html.span [ Html.Attributes.style "color" (cssColor color) ] [ Html.text s ]


{-| One line: its indent becomes a hanging indent, so a long description wraps under itself -}
yamlLine : Int -> List (Html.Html Msg) -> String -> List (Html.Attribute Msg) -> Html.Html Msg
yamlLine indent tokens comment attrs =
    let
        ch n =
            String.fromInt n ++ "ch"
    in
    Html.div
        (attrs
            ++ [ Html.Attributes.style "padding-left" (ch (indent + 4))
        , Html.Attributes.style "text-indent" (ch -4)
        , Html.Attributes.style "white-space" "pre-wrap"
               , Html.Attributes.style "overflow-wrap" "anywhere"
               ]
        )
        (tokens
            ++ [ if comment == "" then
                    Html.text ""

                 else
                    Html.span [ Html.Attributes.class "comment", Html.Attributes.style "color" (cssColor commentColor), Html.Attributes.style "font-style" "italic" ] [ Html.text comment ]
               ]
        )


{-| A line without its indent: an item's dash, a key, a value. Keys are OpenAPI keywords,
primitives or schema names; the writer quotes any value with ": " in it, so the first ": "
ends the key. A member's key drills into it, as in the Example tab, and a $ref goes to the
schema it names. -}
yamlTokens : Maybe LineLink -> String -> List (Html.Html Msg)
yamlTokens link body =
    if String.startsWith "- " body then
        Html.text "- " :: yamlTokens link (String.dropLeft 2 body)

    else if String.startsWith "'" body || String.startsWith "\"" body then
        [ yamlValue body ]

    else
        case String.indexes ": " body of
            i :: _ ->
                let
                    value =
                        String.dropLeft (i + 2) body
                in
                yamlKey link (String.left i body)
                    ++ [ Html.text ": "
                       , case link of
                            Just (GoTo name) ->
                                clickable linkBlue (Select name) ("Go to " ++ name) value

                            _ ->
                                yamlValue value
                       ]

            [] ->
                if String.endsWith ":" body then
                    yamlKey link (String.dropRight 1 body) ++ [ Html.text ":" ]

                else
                    [ yamlValue body ]


yamlKey : Maybe LineLink -> String -> List (Html.Html Msg)
yamlKey link k =
    case link of
        Just (DrillIn parent) ->
            [ clickable schemaKeyColor (Drill ("in:" ++ parent) k) ("Open " ++ k) k ]

        _ ->
            [ span
                (if List.member k openApiKeywords then
                    keywordColor

                 else if List.member k primitiveNames then
                    primitiveKeyColor

                 else
                    schemaKeyColor
                )
                k
            ]


clickable : Color -> Msg -> String -> String -> Html.Html Msg
clickable color msg title s =
    Html.span
        [ Html.Attributes.style "color" (cssColor color)
        , Html.Attributes.style "cursor" "pointer"
        , Html.Attributes.class "link"
        , Html.Attributes.title title
        , Html.Events.onClick msg
        ]
        [ Html.text s ]


yamlValue : String -> Html.Html msg
yamlValue v =
    if List.member v [ "true", "false", "null" ] || String.toFloat v /= Nothing then
        span literalColor v

    else if List.member v [ "{}", "[]", "|", "|-", "|+", ">", ">-", ">+" ] then
        Html.text v

    else
        span stringColor v


primitiveNames : List String
primitiveNames =
    [ "Value", "Unit", "Decimals", "Precision", "StartTime", "EndTime" ]


{-| The lines of an example. Keys are schema names, so each one drills into its schema; the
context is the schema the key belongs to, and whether it is inside an array, whose items'
members are found a level further down. A closed node offers to open the next level.
-}
jsonLines : Dict (List String) String -> Int -> List String -> Maybe String -> ( String, Bool ) -> T.Json -> Bool -> List (Element Msg)
jsonLines collapsed indent path key ( context, inArray ) value isLast =
    let
        lineOf parts =
            row [ paddingEach { left = indent * 18, top = 0, right = 0, bottom = 0 } ] parts

        comma =
            if isLast then
                ""

            else
                ","

        keyPart =
            case key of
                Nothing ->
                    []

                Just k ->
                    [ if List.member k primitiveNames then
                        el [ Font.color primitiveKeyColor ] (text ("\"" ++ k ++ "\""))

                      else
                        el
                            [ pointer
                            , Font.color schemaKeyColor
                            , mouseOver [ Font.color linkHover ]
                            , htmlAttribute (Html.Attributes.class "link")
                            , Events.onClick
                                (Drill
                                    ((if inArray then
                                        "in*:"

                                      else
                                        "in:"
                                     )
                                        ++ context
                                    )
                                    k
                                )
                            ]
                            (text ("\"" ++ k ++ "\""))
                    , text ": "
                    ]

        childContext =
            case key of
                Just k ->
                    k

                Nothing ->
                    context

        children open close items childInArray toPath =
            let
                n =
                    List.length items
            in
            lineOf (keyPart ++ [ text open ])
                :: List.concat
                    (List.indexedMap
                        (\i ( k, v ) -> jsonLines collapsed (indent + 1) (path ++ [ toPath i k ]) k ( childContext, childInArray ) v (i == n - 1))
                        items
                    )
                ++ [ lineOf [ text (close ++ comma) ] ]
    in
    case value of
        T.JObject [] ->
            [ lineOf (keyPart ++ [ text ("{}" ++ comma) ]) ]

        T.JObject kvs ->
            children "{" "}" (List.map (\( k, v ) -> ( Just k, v )) kvs) False (\_ k -> Maybe.withDefault "" k)

        T.JArray [] ->
            [ lineOf (keyPart ++ [ text ("[]" ++ comma) ]) ]

        T.JArray items ->
            children "[" "]" (List.map (\v -> ( Nothing, v )) items) True (\i _ -> String.fromInt i)

        T.JNull ->
            case Dict.get path collapsed of
                Just schema ->
                    [ lineOf
                        (keyPart
                            ++ [ el
                                [ pointer
                                , Font.color linkBlue
                                , mouseOver [ Font.color linkHover ]
                                , htmlAttribute (Html.Attributes.class "link")
                                , htmlAttribute (Html.Attributes.title ("Open " ++ schema ++ " here"))
                                , Events.onClick (OpenExampleAt path)
                                ]
                                (text ("{ … " ++ schema ++ " }"))
                               , text comma
                               ]
                        )
                    ]

                Nothing ->
                    [ lineOf (keyPart ++ [ el [ Font.color literalColor ] (text "null"), text comma ]) ]

        T.JString s ->
            [ lineOf (keyPart ++ [ el [ Font.color stringColor ] (text (E.encode 0 (E.string s) ++ comma)) ]) ]

        T.JNumber f ->
            [ lineOf (keyPart ++ [ el [ Font.color literalColor ] (text (String.fromFloat f ++ comma)) ]) ]

        T.JBool b ->
            [ lineOf
                (keyPart
                    ++ [ el [ Font.color literalColor ]
                            (text
                                (if b then
                                    "true"

                                 else
                                    "false"
                                )
                            )
                       , text comma
                       ]
                )
            ]
