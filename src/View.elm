module View exposing (view)

{-| The page: the top bar, the workspace tabs, the start page and the two panels.
-}

import Browser
import Dict
import Element exposing (..)
import Element.Background as Background
import Element.Border as Border
import Element.Font as Font
import Element.Input as Input
import Html.Attributes
import Model exposing (..)
import Request
import Requests exposing (savingNow)
import Route exposing (Route(..), Source(..))
import View.Dialog exposing (dialogView)
import View.GitHub exposing (pullBar, pullsView, sourceFormView)
import View.List exposing (leftPanel)
import View.Overview exposing (rightPanel)
import View.Palette exposing (..)
import View.Parts exposing (button, clamped, disclosure, minHeightZero, primaryButton)


view : Model -> Browser.Document Msg
view model =
    { title =
        case currentTab model of
            Just ( _, tab ) ->
                (case tab.file of
                    Open _ ->
                        tab.params.selected |> Maybe.map (\s -> s ++ " · ") |> Maybe.withDefault ""

                    _ ->
                        ""
                )
                    ++ tab.title

            Nothing ->
                "Orange Button Taxonomy Editor"
    , body =
        [ -- no focus style of elm-ui's, which shows on a click too: index.html rings keyboard focus only
          layoutWith { options = [ focusStyle { borderColor = Nothing, backgroundColor = Nothing, shadow = Nothing } ] } [ height fill, Font.size 14, Font.family [ Font.typeface "system-ui", Font.sansSerif ], inFront (dialogView model) ]
            (column [ width fill, height fill, minHeightZero ]
                [ topBar model
                , notices model
                , case currentTab model of
                    Just ( db, tab ) ->
                        case tab.file of
                            Open ws ->
                                workspaceView model tab ws

                            CouldNotOpen why ->
                                failedView db tab why

                            Loading ->
                                el [ padding 24, Font.color grey ] (text ("Importing " ++ tab.title ++ "…"))

                    Nothing ->
                        el [ width fill, height fill, minHeightZero, scrollbarY ] (home model)
                , workspaceTabs model
                ]
            )
        ]
    }


{-| Export writes the compact, canonical form; the menu beside it offers the core form, with
one shape per kind, as the importer reads it -}
exportButtons : Model -> Element Msg
exportButtons model =
    let
        choice form label hint =
            Input.button [ width fill, paddingXY 12 8, mouseOver [ Background.color hairline ] ]
                { onPress = Just (ExportYaml form)
                , label =
                    column [ spacing 2 ]
                        [ text label
                        , el [ Font.size 12, Font.color grey ] (text hint)
                        ]
                }

        menu =
            if model.exportMenu then
                column
                    [ alignRight
                    , moveDown 4
                    , Background.color white
                    , Border.width 1
                    , Border.color line
                    , Border.rounded 4
                    , Border.shadow { offset = ( 0, 2 ), size = 0, blur = 8, color = shadow }
                    , htmlAttribute (Html.Attributes.id "export-menu")
                    ]
                    [ choice Request.Compact "Compact YAML" "The canonical form, as written to GitHub"
                    , choice Request.Core "Core form YAML" "One shape per kind, as the importer reads it"
                    ]

            else
                none
    in
    row [ below menu ]
        [ Input.button [ paddingXY 12 6, Border.roundEach { topLeft = 4, bottomLeft = 4, topRight = 0, bottomRight = 0 }, Border.width 1, Border.color line, mouseOver [ Background.color hairline ] ]
            { onPress = Just (ExportYaml Request.Compact), label = text "Export YAML" }
        , Input.button
            -- as tall as Export YAML beside it: the caret alone is shorter than a line of text
            [ height fill
            , paddingXY 8 0
            , Border.roundEach { topLeft = 0, bottomLeft = 0, topRight = 4, bottomRight = 4 }
            , Border.widthEach { top = 1, bottom = 1, right = 1, left = 0 }
            , Border.color line
            , mouseOver [ Background.color hairline ]
            , htmlAttribute (Html.Attributes.attribute "aria-label" "Export options")
            ]
            { onPress = Just ToggleExportMenu, label = disclosure True }
        ]


topBar : Model -> Element Msg
topBar model =
    let
        saving =
            savingNow model
    in
    row [ width fill, paddingXY 16 12, spacing 16, Border.widthEach { bottom = 1, top = 0, left = 0, right = 0 }, Border.color line ]
        ([ link [ Font.semiBold, Font.color ink ]
            { url = "/"
            , label =
                row [ spacing 8 ]
                    [ image [ width (px 22), height (px 22) ] { src = "/ob.ico", description = "" }
                    , text "Orange Button Taxonomy Editor"
                    ]
            }
         ]
            ++ [ el [ width fill ] none ]
            ++ (case currentWorkspace model of
                    Just ws ->
                        [ -- the edit group: nothing until there is something to take back or save
                          row [ spacing 8 ]
                            [ if ws.history.undo + ws.history.redo > 0 then
                                row [ spacing 4 ] [ historyButton saving (InEditor Undo) "Undo" ws.history.undo, historyButton saving (InEditor Redo) "Redo" ws.history.redo ]

                              else
                                none
                            , if ws.changes.unsaved > 0 then
                                button [] (InDialog OpenSave) "Save to GitHub…"

                              else if ws.saved.pull == Nothing && ws.saved.branch /= Nothing then
                                button [] (InDialog (OpenPullDialog "Update the taxonomy")) "Open a pull request…"

                              else
                                none
                            ]
                        , exportButtons model
                        ]

                    Nothing ->
                        []
               )
            ++ [ case model.gitHub.user of
                    Just user ->
                        row [ spacing 8 ]
                            [ el [ Font.color grey, htmlAttribute (Html.Attributes.id "signed-in-as") ] (text ("@" ++ user.login))
                            , if List.member PSignOut (Dict.values model.pending) then
                                el [ Font.color grey ] (text "Signing out once nothing is being sent to GitHub…")

                              else
                                button [] SignOut "Sign out"
                            ]

                    Nothing ->
                        button [] (InDialog OpenSignIn) "Sign in to GitHub"
               ]
        )


{-| The open workspaces, as tabs along the bottom of the window like a spreadsheet's sheets,
with a + after them to open a file. The bar is the last row of the page's column, so the
views above shrink to make room and nothing is drawn under it. -}
workspaceTabs : Model -> Element Msg
workspaceTabs model =
    if Dict.isEmpty model.tabs then
        none

    else
        row
            [ width fill
            , paddingXY 12 0
            , spacing 2
            , Background.color hairline
            , Border.widthEach { top = 1, bottom = 0, left = 0, right = 0 }
            , Border.color line
            , htmlAttribute (Html.Attributes.id "workspace-tabs")
            , htmlAttribute (Html.Attributes.attribute "role" "navigation")
            , htmlAttribute (Html.Attributes.attribute "aria-label" "Workspaces")
            ]
            (List.map (\( db, tab ) -> workspaceTab (model.page == OnTab db) db tab) (Dict.toList model.tabs)
                ++ [ openFileTab ]
            )


{-| One tab: its title, a mark for unsaved changes, loading or a failure, and its × -}
workspaceTab : Bool -> String -> Tab -> Element Msg
workspaceTab active db tab =
    row
        ([ moveUp 1
         , Border.roundEach { topLeft = 0, topRight = 0, bottomLeft = 4, bottomRight = 4 }
         , mouseOver [ Background.color white ]
         , htmlAttribute (Html.Attributes.class "workspace-tab")
         ]
            ++ (if active then
                    [ Background.color white
                    , Font.color orange
                    , Font.semiBold
                    , Border.widthEach { top = 0, bottom = 1, left = 1, right = 1 }
                    , Border.color line
                    ]

                else
                    [ Font.color inkSoft, Border.width 1, Border.color clear ]
               )
        )
        [ link
            ([ paddingEach { top = 8, bottom = 8, left = 16, right = 4 } ]
                ++ (if active then
                        [ htmlAttribute (Html.Attributes.attribute "aria-current" "page") ]

                    else
                        []
                   )
            )
            { -- where it was left
              url = Route.toString (InWorkspace tab.source tab.params)
            , label =
                row []
                    [ text tab.title
                    , case tab.file of
                        Open ws ->
                            if ws.changes.unsaved > 0 then
                                text " ●"

                            else
                                none

                        Loading ->
                            text " …"

                        CouldNotOpen _ ->
                            el [ Font.color red, htmlAttribute (Html.Attributes.title "Could not be opened") ] (text " !")
                    ]
            }
        , Input.button
            [ paddingXY 6 2
            , Border.rounded 4
            , Font.color grey
            , Font.regular
            , mouseOver [ Background.color line ]
            , htmlAttribute (Html.Attributes.attribute "aria-label" ("Close " ++ tab.title))
            , htmlAttribute (Html.Attributes.title ("Close " ++ tab.title))
            ]
            { onPress = Just (CloseWorkspace db), label = text "×" }
        , el [ width (px 6) ] none
        ]


{-| What a tab shows when its file could not be opened. A file from disk is not tried again: its
text would only fail the same way. -}
failedView : String -> Tab -> String -> Element Msg
failedView db tab why =
    column [ width fill, height fill, padding 24, spacing 16 ]
        [ couldNotOpen tab.title why
        , case tab.source of
            Local _ ->
                button [] PickFile "Open a file…"

            _ ->
                button [] (OpenAgain db) "Try again"
        ]


couldNotOpen : String -> String -> Element Msg
couldNotOpen title err =
    paragraph [ width (fill |> maximum 720), htmlAttribute (Html.Attributes.attribute "role" "alert") ]
        [ text ("Could not open " ++ title ++ ": " ++ err) ]


{-| The start screen, where a new workspace is opened, as a + after the last tab, like a
spreadsheet's new sheet -}
openFileTab : Element Msg
openFileTab =
    link
        [ paddingXY 12 4
        , moveUp 1
        , Font.size 18
        , Font.color inkSoft
        , Border.rounded 4
        , mouseOver [ Background.color white ]
        , htmlAttribute (Html.Attributes.attribute "aria-label" "Open a taxonomy")
        , htmlAttribute (Html.Attributes.title "Open a taxonomy")
        ]
        { url = "/", label = text "+" }


historyButton : Bool -> Msg -> String -> Int -> Element Msg
historyButton off msg label n =
    let
        counted =
            if n == 0 then
                label

            else
                label ++ " (" ++ String.fromInt n ++ ")"
    in
    if off || n == 0 then
        el [ paddingXY 12 6, Border.rounded 4, Border.width 1, Border.color line, Font.color faint ] (text counted)

    else
        button [] msg counted


notices : Model -> Element Msg
notices model =
    column [ width fill ]
        [ case model.error of
            Just err ->
                row [ width fill, paddingXY 16 8, spacing 12, Background.color redTint ]
                    [ clamped 3 [] err, el [ alignTop ] (button [] DismissError "Dismiss") ]

            Nothing ->
                none
        , case ( model.status, model.page ) of
            ( Just status, OnTab _ ) ->
                el [ paddingXY 16 6, Font.color grey ] (text status)

            _ ->
                none
        , if savingNow model then
            el [ paddingXY 16 6, Font.color grey, htmlAttribute (Html.Attributes.id "saving") ]
                (text "Saving to GitHub. You can edit this again once it is done.")

          else
            none
        ]


home : Model -> Element Msg
home model =
    column [ centerX, paddingXY 24 48, spacing 24, width (fill |> maximum 720) ]
        [ el [ Font.size 24, Font.semiBold ] (text "Orange Button Taxonomy Editor")
        , paragraph [ Font.color grey ]
            [ text "Browse and edit the Orange Button taxonomy. Open the taxonomy that comes with the editor, a file of your own, a branch from GitHub or a pull request. Edits stay in this browser tab until you export them or save them to a branch on GitHub." ]
        , row [ spacing 12 ]
            [ primaryButton OpenBundled "Open Master-OB-OpenAPI.yaml"
            , button [] PickFile "Open a file…"
            ]
        , sourceFormView model
        , pullsView model
        ]


workspaceView : Model -> Tab -> Workspace -> Element Msg
workspaceView model tab ws =
    column [ width fill, height fill, minHeightZero ]
        [ case ws.saved.pull of
            Just pr ->
                pullBar model.gitHub pr

            Nothing ->
                none
        , row [ width fill, height fill, minHeightZero, clip ]
            [ leftPanel { canEdit = not (savingNow model) } tab.params ws
            , rightPanel model tab ws
            ]
        ]
