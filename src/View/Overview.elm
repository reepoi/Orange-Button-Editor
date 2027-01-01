module View.Overview exposing (rightPanel)

{-| The right panel, and the overview it shows when no schema is selected.
-}

import Dict
import Element exposing (..)
import Element.Background as Background
import Element.Border as Border
import Element.Events as Events
import Element.Font as Font
import Html.Attributes
import Model exposing (..)
import Requests exposing (savingNow)
import Route exposing (SchemaTab(..))
import Set
import Taxonomy as T
import View.Changes exposing (changesView)
import View.Code exposing (definitionView, exampleView)
import View.List exposing (changeCount)
import View.Palette exposing (..)
import View.Parts exposing (actionLink, countedHeading, countedSection, minHeightZero, ruledRow, thousands)
import View.Schema exposing (details, headerView, origin, tabBar, usedByView)


rightPanel : Model -> Tab -> Workspace -> Element Msg
rightPanel model tab ws =
    column [ width fill, height fill, minHeightZero, scrollbarY, padding 24, spacing 16 ]
        (if tab.params.changes then
            changesView model tab ws

         else
            case ws.schema of
                Nothing ->
                    [ overview tab ws ]

                Just page ->
                    let
                        canEdit =
                            not (savingNow model)

                        ctx =
                            { editing = model.editing && canEdit, page = page }
                    in
                    case page.header of
                        Asking ->
                            [ el [ Font.color grey ] (text ("Loading " ++ page.name ++ "…")) ]

                        NoSuchSchema ->
                            [ el [ Font.color grey ] (text ("There is no schema named " ++ page.name ++ ".")) ]

                        Found header ->
                            [ headerView ctx ws header
                            , tabBar { canEdit = canEdit, editing = model.editing } tab.params.tab
                            , case tab.params.tab of
                                Details ->
                                    details ctx header

                                UsedBy ->
                                    usedByView ctx.page

                                Example ->
                                    exampleView ctx.page

                                OpenApi ->
                                    definitionView ctx.page.definition
                            ]
        )


{-| With no schema chosen, what the file holds and what needs attention: its schemas by kind,
then its warnings and problems by rule and kind. Every number opens the list of those
schemas (design doc, Visual design) -}
overview : Tab -> Workspace -> Element Msg
overview tab ws =
    let
        all =
            Dict.values ws.problems |> List.concat

        ofSeverity severity =
            List.filter (\x -> x.severity == severity) all

        summary =
            ws.overview

        warnings =
            List.length (ofSeverity "soft")

        problems =
            List.length (ofSeverity "hard")

        counted n one many =
            thousands n ++ " " ++ (if n == 1 then one else many)
    in
    column [ width fill, spacing 32 ]
        [ column [ width fill, spacing 8 ]
            [ el [ Font.size 24, Font.semiBold ] (text tab.title)
            , paragraph []
                ((case summary of
                    Just sm ->
                        [ text (counted (Dict.size sm.kinds) "schema" "schemas" ++ ", ") ]

                    Nothing ->
                        []
                 )
                    ++ [ if warnings == 0 then
                            text "no warnings"

                         else
                            el [ Font.color amber ] (text (counted warnings "warning" "warnings"))
                       , text ", "
                       , if problems == 0 then
                            text "no problems"

                         else
                            searchLink [ Font.color red ] "problems" (counted problems "problem" "problems")
                       , text ". Choose a schema from the list, or follow a number below."
                       ]
                    ++ origin tab.source ws.saved
                )
            ]
        , case summary of
            Just sm ->
                wrappedRow [ spacing 48, width fill ]
                    (kindsTable sm
                        :: List.filterMap (\( title, color, severity ) -> rulesTable sm title color (ofSeverity severity))
                            [ ( "Problems", red, "hard" ), ( "Warnings", amber, "soft" ) ]
                    )

            Nothing ->
                el [ Font.color grey ] (text "Counting…")
        , countedSection "Changes"
            (changeCount ws)
            [ if changeCount ws == 0 then
                el [ Font.color grey ] (text "No edits since it was opened.")

              else
                row [ spacing 8 ] [ text ((if changeCount ws == 1 then "One edit" else thousands (changeCount ws) ++ " edits") ++ " since it was opened."), actionLink linkBlue (ShowChanges True) "Show the change log" ]
            ]
        ]


{-| The kinds in the order of the list's tags, each a search -}
overviewKinds : List ( String, String )
overviewKinds =
    [ ( "element", "element" ), ( "item_type", "item type" ), ( "object", "object" ), ( "array", "array" ) ]


kindsTable : Overview -> Element Msg
kindsTable sm =
    let
        count k =
            Dict.values sm.kinds |> List.filter ((==) k) |> List.length

        most =
            overviewKinds |> List.map (Tuple.first >> count) |> List.maximum |> Maybe.withDefault 1 |> max 1
    in
    column [ spacing 8, alignTop ]
        [ countedHeading "Schemas" (Dict.size sm.kinds)
        , numberTable
            [ ( "Kind", px 90, False ), ( "Count", px 56, True ), ( "", px 130, False ) ]
            (List.map
                (\( k, label ) ->
                    [ text label
                    , searchLink [] ("kind:" ++ k) (thousands (count k))
                    , -- the count's share of the largest, so kinds compare at a glance
                      el [ width (px (round (130 * toFloat (count k) / toFloat most))), height (px 6), centerY, Background.color lineStrong, Border.rounded 2 ] none
                    ]
                )
                overviewKinds
            )
        , paragraph [ Font.size 12, Font.color grey ]
            [ text
                (if sm.deprecated == 0 then
                    "None deprecated. "

                 else
                    ""
                )
            , if sm.deprecated == 0 then
                none

              else
                searchLink [] "deprecated" (thousands sm.deprecated ++ " deprecated. ")
            , text "The list leaves out item types: search "
            , searchLink [ Font.family [ Font.monospace ] ] "kind:any" "kind:any"
            , text " to see them."
            ]
        ]


{-| A rule of the checks as the overview names it, the search that lists the schemas that
break it, and the kinds it can apply to -}
ruleInOverview : String -> ( String, Maybe String, List String )
ruleInOverview rule =
    case rule of
        "empty_description" ->
            ( "No description", Just "undescribed", List.map Tuple.first overviewKinds )

        "unused" ->
            ( "Used by nothing", Just "unused", [ "element", "item_type" ] )

        "no_primitives" ->
            ( "No primitives", Nothing, [ "item_type" ] )

        "name_case" ->
            ( "Not upper camel case", Nothing, List.map Tuple.first overviewKinds )

        "name_characters" ->
            ( "Name has other characters", Nothing, List.map Tuple.first overviewKinds )

        _ ->
            ( String.replace "_" " " rule |> (\r -> String.toUpper (String.left 1 r) ++ String.dropLeft 1 r), Nothing, List.map Tuple.first overviewKinds )


{-| Problems or warnings by rule and kind; nothing when there are none -}
rulesTable : Overview -> String -> Color -> List T.Problem -> Maybe (Element Msg)
rulesTable sm title color found =
    if List.isEmpty found then
        Nothing

    else
        let
            rules =
                found |> List.map .rule |> Set.fromList |> Set.toList

            cell rule ( k, _ ) =
                let
                    ( _, filter, applies ) =
                        ruleInOverview rule

                    n =
                        found |> List.filter (\x -> x.rule == rule && Dict.get x.name sm.kinds == Just k) |> List.length
                in
                if not (List.member k applies) then
                    -- the rule never applies to this kind
                    el [ Font.color faint ] (text "–")

                else if n == 0 then
                    el [ Font.color faint ] (text "0")

                else
                    searchLink [] (Maybe.withDefault "problems" filter ++ " kind:" ++ k) (thousands n)
        in
        Just
            (column [ spacing 8, alignTop ]
                [ row [ spacing 8, Font.size 16 ]
                    [ el [ Font.semiBold ] (text title), el [ Font.color color ] (text (thousands (List.length found))) ]
                , numberTable
                    (( "Rule", px 130, False ) :: List.map (\( _, label ) -> ( label, px 64, True )) overviewKinds ++ [ ( "All", px 48, True ) ])
                    (List.map
                        (\rule ->
                            let
                                ( label, _, _ ) =
                                    ruleInOverview rule
                            in
                            text label
                                :: List.map (cell rule) overviewKinds
                                ++ [ text (thousands (List.length (List.filter (\x -> x.rule == rule) found))) ]
                        )
                        rules
                    )
                , el [ Font.size 12, Font.color grey ] (text "Each number lists those schemas.")
                ]
            )


{-| A small table of figures: numeric columns, header included, are set to the right, so
the digits line up (design doc, Visual design) -}
numberTable : List ( String, Length, Bool ) -> List (List (Element Msg)) -> Element Msg
numberTable columns rows =
    let
        cellOf ( _, w, numeric ) pad content =
            el [ width w, paddingEach pad, htmlAttribute (Html.Attributes.style "min-width" "0") ]
                (el
                    [ if numeric then
                        alignRight

                      else
                        alignLeft
                    , htmlAttribute (Html.Attributes.style "font-variant-numeric" "tabular-nums")
                    ]
                    content
                )
    in
    column []
        (ruledRow line [ Font.size 12, Font.color grey, spacing 12 ] (List.map (\c -> let ( label, _, _ ) = c in cellOf c { top = 0, bottom = 6, left = 0, right = 0 } (text label)) columns)
            :: List.map
                (\cells ->
                    ruledRow hairline [ spacing 12 ] (List.map2 (\c content -> cellOf c { top = 6, bottom = 6, left = 0, right = 0 } content) columns cells)
                )
                rows
        )


searchLink : List (Attribute Msg) -> String -> String -> Element Msg
searchLink attrs q label =
    el ([ pointer, Font.color linkBlue, mouseOver [ Font.color linkHover ], htmlAttribute (Html.Attributes.class "link"), Events.onClick (SearchFor q) ] ++ attrs) (text label)
