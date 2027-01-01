module View.List exposing (changeCount, leftPanel)

{-| The left panel: the search box and the list of schemas.
-}

import Dict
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
import Route exposing (Params)
import Search
import Set
import Suggest exposing (visibleCompletions)
import Taxonomy as T
import View.Palette exposing (..)
import View.Parts exposing (actionLink, closeMark, disclosure, kindSuffix, kindTag, minHeightZero, suffixHtml)


{-| Filters as pills before the input; a list of completions under it while a word is
being typed. The keys the list needs are kept from the input; so is Backspace when it
takes back a pill. -}
searchBox : ListPage -> Element Msg
searchBox l =
    let
        box =
            l.searchBox

        shown =
            visibleCompletions l

        open =
            not (List.isEmpty shown)

        keys =
            Html.Events.preventDefaultOn "keydown"
                (D.field "key" D.string
                    |> D.andThen
                        (\k ->
                            if open && List.member k [ "ArrowDown", "ArrowUp", "Enter", "Tab" ] then
                                D.succeed ( SearchKey k, True )

                            else if k == "Escape" then
                                D.succeed ( SearchKey k, False )

                            else if k == "Backspace" && box.input == "" && not (List.isEmpty box.pills) then
                                D.succeed ( SearchKey k, True )

                            else
                                D.fail "typing"
                        )
                )

        pill i f =
            row [ spacing 4, paddingXY 8 4, Background.color orangeTint, Border.rounded 12, Font.size 12 ]
                [ el [ Font.family [ Font.monospace ] ] (text (Search.toText f))
                , closeMark ("Remove " ++ Search.toText f) (RemovePill i)
                ]

        option i ( chosen, note ) =
            row
                ([ width fill
                 , spacing 12
                 , paddingXY 12 6
                 , pointer
                 , htmlAttribute (Html.Attributes.attribute "role" "option")
                 , htmlAttribute (Html.Attributes.attribute "aria-selected" (if i == l.completionIndex then "true" else "false"))
                 , htmlAttribute (Html.Events.preventDefaultOn "mousedown" (D.succeed ( AcceptCompletion chosen, True )))
                 ]
                    ++ (if i == l.completionIndex then
                            [ Background.color orangeTint ]

                        else
                            []
                       )
                )
                [ el [ Font.family [ Font.monospace ], Font.size 12 ] (text chosen)
                , el [ alignRight, Font.color grey, Font.size 12 ] (text note)
                ]

        list =
            if open then
                column
                    [ width fill
                    , moveDown 2
                    , Background.color white
                    , Border.width 1
                    , Border.color line
                    , Border.rounded 4
                    , Border.shadow { offset = ( 0, 2 ), size = 0, blur = 6, color = shadow }
                    , htmlAttribute (Html.Attributes.attribute "role" "listbox")
                    , htmlAttribute (Html.Attributes.attribute "aria-label" "Completions")
                    ]
                    (List.indexedMap option shown)

            else
                none
    in
    -- One wrapping row, so the input follows the last pill and takes the rest of its line. The
    -- input comes first in the DOM, so adding or removing a pill never moves it (Elm would
    -- replace it and lose the focus); CSS order shows it after the pills.
    wrappedRow
        [ width fill
        , spacing 6
        , padding 4
        , Border.width 1
        , Border.color line
        , Border.rounded 4
        , below list
        , pointer
        , Events.onClick FocusSearch
        ]
        (el [ width (fill |> minimum 120), htmlAttribute (Html.Attributes.style "order" "1") ]
            (Input.text
                [ width fill
                , paddingXY 6 4
                , Border.width 0
                , htmlAttribute (Html.Attributes.id "search")
                , htmlAttribute keys
                , htmlAttribute (Html.Attributes.attribute "autocomplete" "off")
                , Events.onLoseFocus CloseCompletions
                , Events.onFocus SearchFocused
                ]
                { onChange = SearchChanged
                , text = box.input
                , placeholder =
                    -- always one, empty beside pills: elm-ui builds a different DOM without
                    -- it, which would replace the input and lose the focus
                    Just
                        (Input.placeholder []
                            (text
                                (if List.isEmpty box.pills then
                                    "Search schemas"

                                 else
                                    ""
                                )
                            )
                        )
                , label = Input.labelHidden "Search"
                }
            )
            :: List.indexedMap pill box.pills
        )


{-| How many edits a workspace's changes are -}
changeCount : Workspace -> Int
changeCount ws =
    ws.changes.own |> Maybe.map (.edits >> List.length) |> Maybe.withDefault 0


leftPanel : { canEdit : Bool } -> Params -> Workspace -> Element Msg
leftPanel { canEdit } p ws =
    let
        l =
            ws.list
    in
    column
        [ width (px 380)
        , height fill
        , minHeightZero
        , Border.widthEach { right = 1, left = 0, top = 0, bottom = 0 }
        , Border.color line
        ]
        [ column [ width fill, padding 12, spacing 8 ]
            [ searchBox l
            , crumbs l.trail
            , row [ width fill, Font.color grey, Font.size 12 ]
                [ text
                    (case l.count of
                        Just n ->
                            String.fromInt n
                                ++ (if n == 1 then
                                        " schema"

                                    else
                                        " schemas"
                                   )

                        Nothing ->
                            "…"
                    )
                , el [ alignRight, paddingXY 12 0 ]
                    (if changeCount ws > 0 then
                        actionLink grey (ShowChanges True) ("Changes (" ++ String.fromInt (changeCount ws) ++ ")")

                     else
                        -- no changes of its own: the view compares it with something else
                        el [ htmlAttribute (Html.Attributes.title "No changes. Compare it with another branch or workspace.") ]
                            (actionLink grey (ShowChanges True) "Compare…")
                    )
                , if canEdit then
                    el [ paddingXY 12 0 ] (actionLink grey (InDialog OpenNew) "+ New schema")

                  else
                    none
                ]
            , case l.state of
                ListFailed err ->
                    paragraph [ Font.color red ] [ text err ]

                _ ->
                    none
            ]
        , column
            [ width fill
            , height fill
            , minHeightZero
            , scrollbarY
            , htmlAttribute (Html.Attributes.id "schema-list")
            , htmlAttribute
                (Html.Events.on "scroll"
                    (D.map3 Scroll
                        (D.at [ "target", "scrollTop" ] D.float)
                        (D.at [ "target", "scrollHeight" ] D.float)
                        (D.at [ "target", "clientHeight" ] D.float)
                        |> D.map ListScrolled
                    )
                )
            ]
            (List.concatMap (listRows p ws []) l.rows
                ++ [ -- not while new rows are about to replace the ones shown
                     if l.state == Extending || (List.isEmpty l.rows && List.member l.state [ Replacing, Refreshing ]) then
                        el [ padding 12, Font.color grey ] (text "Loading…")

                     else
                        none
                   ]
            )
        ]


crumbs : List Crumb -> Element Msg
crumbs trail =
    if List.isEmpty trail then
        none

    else
        wrappedRow [ spacing 6, Font.size 12 ]
            (List.indexedMap
                (\i c -> el [ pointer, Font.color linkBlue, mouseOver [ Font.color linkHover ], Events.onClick (GoCrumb i) ] (text (c.label ++ " ›")))
                trail
            )


{-| A row of the list, and under an open object or array the rows of its members, indented
a step for each level. The path is the row's and its open ancestors' names from the top. -}
listRows : Params -> Workspace -> List String -> T.ListRow -> List (Element Msg)
listRows p ws parents r =
    let
        path =
            parents ++ [ r.name ]

        expandable =
            r.kind == "object" || r.kind == "array"

        open =
            expandable && Set.member path ws.list.open

        members =
            if open then
                case Dict.get r.name ws.list.members of
                    Just [] ->
                        [ el [ paddingEach { left = 12 + 16 * List.length path + 20, right = 12, top = 4, bottom = 4 }, Font.size 12, Font.color grey ]
                            (text
                                (if r.kind == "array" then
                                    "no items"

                                 else
                                    "no members"
                                )
                            )
                        ]

                    Just rows ->
                        List.concatMap (listRows p ws path) rows

                    Nothing ->
                        [ el [ paddingEach { left = 12 + 16 * List.length path + 20, right = 12, top = 4, bottom = 4 }, Font.size 12, Font.color grey ] (text "Loading…") ]

            else
                []

        -- a line down from the open triangle's point to the last member, so it shows where
        -- the members end without indenting them further; drawn in front of the rows, whose
        -- backgrounds would hide it, and letting clicks through
        guide =
            el
                [ width (px 1)
                , height fill
                , moveRight (toFloat (12 + 16 * List.length parents + 5))
                , Background.color faint
                , htmlAttribute (Html.Attributes.style "pointer-events" "none")
                ]
                none
    in
    if List.isEmpty members then
        [ listRow ws p (List.length parents) expandable open path r ]

    else
        [ listRow ws p (List.length parents) expandable open path r
        , column [ width fill, inFront guide ] members
        ]


listRow : Workspace -> Params -> Int -> Bool -> Bool -> List String -> T.ListRow -> Element Msg
listRow ws p depth expandable open path r =
    let
        selected =
            p.selected == Just r.name

        problems =
            Dict.get r.name ws.problems |> Maybe.withDefault []

        hard =
            List.any (\x -> x.severity == "hard") problems
    in
    row
        [ width fill
        , paddingEach { left = 16 * depth, right = 12, top = 0, bottom = 0 }
        , spacing 8
        , pointer
        , Events.onClick (Select r.name)
        , Background.color
            (if selected then
                orangeTint
             else
                white
            )
        , mouseOver [ Background.color wash ]
        ]
        [ -- the disclosure toggles the members without selecting the row; it takes the whole
          -- block left of the name, the row's height, so it needs no aim
          if expandable then
            el
                [ width (px 24)
                , height fill
                , paddingEach { left = 12, right = 2, top = 0, bottom = 0 }
                , Font.color grey
                , Font.size 12
                , mouseOver [ Font.color ink ]
                , htmlAttribute (Html.Events.stopPropagationOn "click" (D.succeed ( ToggleListMembers path, True )))
                , htmlAttribute
                    (Html.Attributes.title
                        (if open then
                            "Hide its " ++ membersWord r.kind

                         else
                            "Show its " ++ membersWord r.kind
                        )
                    )
                ]
                (disclosure open)

          else
            el [ width (px 24) ] none
        , el
            -- clip cuts at the text's line box, so the padding inside it keeps descenders (g, y);
            -- the row's own height comes from it, so the disclosure's block is the row's height
            ([ width fill, clip, paddingXY 0 8 ]
                ++ (if r.deprecated then
                        [ Font.strike, Font.color grey, htmlAttribute (Html.Attributes.title "deprecated") ]

                    else
                        []
                   )
            )
            (nameWithKind r.name r.kind)
        , if List.member r.name ws.changes.changed then
            el [ Font.color orange, Font.size 12, htmlAttribute (Html.Attributes.title "changed") ] (text "●")

          else
            none
        , if hard then
            el [ Font.color red, Font.semiBold ] (text "!")

          else
            none
        , -- the kind, quiet and right-aligned, so the names lead (design doc, Visual design)
          el [ width (px 64) ] (el [ alignRight ] (kindTag r.kind))
        ]


membersWord : String -> String
membersWord kind =
    if kind == "array" then
        "items"

    else
        "members"


{-| A schema's name with its kind's suffix, the suffix grey -}
nameWithKind : String -> String -> Element msg
nameWithKind name kind =
    case kindSuffix kind of
        "" ->
            text name

        suffix ->
            -- one run of text, so it clips and copies as one name
            html (Html.span [] (Html.span [] [ Html.text name ] :: suffixHtml suffix))
