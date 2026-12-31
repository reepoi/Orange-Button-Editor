module View.GitHub exposing (pullBar, pullsView, sourceFields, sourceFormView)

{-| The view of GitHub: choosing a source, the pull request list and a pull request's bar.
-}

import Element exposing (..)
import Element.Background as Background
import Element.Border as Border
import Element.Events as Events
import Element.Font as Font
import Element.Input as Input
import GitHub exposing (shownSuggestions, taxonomyOwnerAndName)
import Html.Attributes
import Html.Events
import Json.Decode as D
import Model exposing (..)
import Request
import Route exposing (Source(..))
import View.Palette exposing (..)
import View.Parts exposing (button, primaryButton)


{-| The taxonomy repository's open pull requests, each opened by a click -}
pullsView : Model -> Element Msg
pullsView model =
    let
        ( owner, name ) =
            taxonomyOwnerAndName model.gitHub
    in
    column [ spacing 8, width fill, paddingEach { top = 12, bottom = 0, left = 0, right = 0 }, htmlAttribute (Html.Attributes.id "open-pulls") ]
        [ el [ Font.size 16, Font.semiBold ] (text ("Pull requests in " ++ model.gitHub.taxonomyRepo))
        , case model.gitHub.pulls of
            Nothing ->
                el [ Font.color grey, Font.size 12 ] (text "Asking GitHub…")

            Just (Err err) ->
                paragraph [ Font.color grey, Font.size 12 ] [ text ("Could not list them: " ++ err) ]

            Just (Ok []) ->
                el [ Font.color grey, Font.size 12 ] (text "None are open.")

            Just (Ok pulls) ->
                column [ spacing 2, width fill ]
                    (List.map
                        (\pr ->
                            link [ width fill, paddingXY 8 6, Border.rounded 4, mouseOver [ Background.color hairline ] ]
                                { url = tabUrl model (Pull { owner = owner, repo = name, number = pr.number })
                                , label =
                                    row [ spacing 12, width fill ]
                                        [ el [ Font.color grey, Font.size 12 ] (text ("#" ++ String.fromInt pr.number))
                                        , paragraph [ Font.size 14 ]
                                            [ text pr.title
                                            , if pr.draft then
                                                el [ Font.color grey ] (text " (draft)")

                                              else
                                                none
                                            ]
                                        , el [ alignRight, Font.color grey, Font.size 12 ] (text ("@" ++ pr.author ++ " · " ++ pr.head))
                                        ]
                                }
                        )
                        pulls
                    )
        ]


{-| Opening from GitHub: owner, repository and ref, each with its suggestions -}
sourceFormView : Model -> Element Msg
sourceFormView model =
    column [ spacing 12, width fill, paddingEach { top = 12, bottom = 0, left = 0, right = 0 } ]
        [ el [ Font.size 16, Font.semiBold ] (text "From GitHub")
        , sourceFields StartForm model.gitHub model.startForm "source" "Open"
        , paragraph [ Font.color grey, Font.size 12 ]
            [ text "Suggestions are the taxonomy repository, its forks and you, when signed in. Paste a link to a GitHub branch into any field to fill all three, or a link to a pull request to open it." ]
        ]


{-| The owner, repository and ref fields of a source form, with their suggestions, and
the button that opens or compares; ids start with the prefix -}
sourceFields : FormPlace -> GitHubInfo -> SourceForm -> String -> String -> Element Msg
sourceFields place gitHub f prefix action =
    let
        field which id label w value =
            let
                shown =
                    shownSuggestions gitHub f which

                dropdown =
                    if List.isEmpty shown then
                        none

                    else
                        column
                            [ width (fill |> minimum 240)
                            , moveDown 2
                            , htmlAttribute (Html.Attributes.style "max-height" "260px")
                            , htmlAttribute (Html.Attributes.style "overflow-y" "auto")
                            , Background.color white
                            , Border.width 1
                            , Border.color line
                            , Border.rounded 4
                            , Border.shadow { offset = ( 0, 2 ), size = 0, blur = 6, color = shadow }
                            , htmlAttribute (Html.Attributes.attribute "role" "listbox")
                            , htmlAttribute (Html.Attributes.id (id ++ "-options"))
                            ]
                            (List.indexedMap
                                (\i ( v, note ) ->
                                    row
                                        ([ width fill
                                         , spacing 12
                                         , paddingXY 12 6
                                         , pointer
                                         , htmlAttribute (Html.Attributes.attribute "role" "option")
                                         , htmlAttribute (Html.Attributes.attribute "aria-selected" (if i == f.index then "true" else "false"))
                                         , htmlAttribute (Html.Events.preventDefaultOn "mousedown" (D.succeed ( SourcePick which v, True )))
                                         ]
                                            ++ (if i == f.index then
                                                    [ Background.color orangeTint ]

                                                else
                                                    []
                                               )
                                        )
                                        [ el [ Font.size 12 ] (text v), el [ alignRight, Font.color grey, Font.size 12 ] (text note) ]
                                )
                                shown
                            )

                keys =
                    Html.Events.preventDefaultOn "keydown"
                        (D.field "key" D.string
                            |> D.andThen
                                (\k ->
                                    if List.member k [ "ArrowDown", "ArrowUp", "Enter" ] then
                                        D.succeed ( SourceKey which k, True )

                                    else if k == "Escape" then
                                        D.succeed ( SourceKey which k, False )

                                    else
                                        D.fail "typing"
                                )
                        )
            in
            el [ width (px w), below dropdown ]
                (Input.text
                    [ paddingXY 8 6
                    , htmlAttribute (Html.Attributes.id id)
                    , htmlAttribute (Html.Attributes.attribute "autocomplete" "off")
                    , htmlAttribute (Html.Attributes.attribute "spellcheck" "false")
                    , htmlAttribute keys
                    , Events.onFocus (SourceFocus which)
                    , Events.onLoseFocus SourceBlur
                    ]
                    { onChange = SourceInput which
                    , text = value
                    , placeholder = Nothing
                    , label = Input.labelAbove [ Font.color grey, Font.size 12 ] (text label)
                    }
                )
    in
    Element.map (InSourceForm place) <|
        wrappedRow [ spacing 12 ]
            [ field OwnerField (prefix ++ "-owner") "Owner" 170 f.owner
            , field RepoField (prefix ++ "-repo") "Repository" 220 f.repo
            , field RefField (prefix ++ "-ref") "Branch, tag or commit" 180 f.ref
            , el [ alignBottom ] (primaryButton SourceSubmit action)
            ]


{-| A pull request workspace's bar: what it is, where it stands, and reviewing and merging
it (design doc, GitHub integration, Pull requests) -}
pullBar : GitHubInfo -> PullInfo -> Element Msg
pullBar gitHub pr =
    let
        mine =
            Maybe.map .login gitHub.user == Just pr.author

        stateColor =
            case pr.state of
                "open" ->
                    openGreen
                "merged" ->
                    mergedPurple
                _ ->
                    grey

        standing =
            if pr.state /= "open" then
                ""

            else
                case ( pr.mergeable, pr.mergeableState ) of
                    ( Nothing, _ ) ->
                        "GitHub is still working out whether it can be merged."

                    ( Just False, _ ) ->
                        "It conflicts with " ++ pr.baseRef ++ "."

                    ( _, "blocked" ) ->
                        "Merging is blocked: a review or check that " ++ pr.baseRef ++ " requires is missing."

                    ( _, "behind" ) ->
                        "It is behind " ++ pr.baseRef ++ "."

                    ( _, "unstable" ) ->
                        "Some checks are failing."

                    _ ->
                        ""

        head =
            (if pr.headRepo == pr.repo then
                ""

             else
                (List.head (String.split "/" pr.headRepo) |> Maybe.withDefault pr.headRepo) ++ ":"
            )
                ++ pr.headRef
    in
    row
        [ width fill
        , paddingXY 16 8
        , spacing 12
        , Background.color wash
        , Border.widthEach { bottom = 1, top = 0, left = 0, right = 0 }
        , Border.color line
        , htmlAttribute (Html.Attributes.id "pull-bar")
        ]
        [ el [ paddingXY 8 4, Border.rounded 12, Background.color stateColor, Font.color white, Font.size 12 ] (text pr.state)
        , newTabLink [ Font.semiBold ] { url = pr.url, label = text ("#" ++ String.fromInt pr.number ++ " " ++ pr.title) }
        , el [ Font.color grey, Font.size 12 ] (text ("@" ++ pr.author ++ " · " ++ head ++ " → " ++ pr.baseRef))
        , el [ Font.color grey, Font.size 12, htmlAttribute (Html.Attributes.id "pull-standing") ] (text standing)
        , el [ width fill ] none
        , if pr.state == "open" && not mine then
            row [ spacing 8 ] [ button [] (InDialog (OpenReview Request.Approve)) "Approve…", button [] (InDialog (OpenReview Request.RequestChanges)) "Request changes…" ]

          else
            none
        , if pr.state == "open" && pr.canMerge && pr.mergeable == Just True && gitHub.user /= Nothing then
            primaryButton (InDialog OpenMerge) "Merge…"

          else
            none
        , button [] RefreshPull "Refresh"
        ]
