module View.Dialog exposing (dialogView)

{-| The dialogs.
-}

import Dialogs exposing (commitsOnto)
import Dict
import Element exposing (..)
import Element.Background as Background
import Element.Border as Border
import Element.Events as Events
import Element.Font as Font
import Element.Input as Input
import Html.Attributes
import Model exposing (..)
import Request
import Route exposing (Source(..))
import Taxonomy as T exposing (kindLabel)
import View.Palette exposing (..)
import View.Parts exposing (button, closeMark, dialogError, kindTag, kindTitle, mixedKindTag, onKey, primaryButton, relationLabel, suggestionBox, thousands)
import View.Schema exposing (itemsAreChoice)


dialogView : Model -> Element Msg
dialogView model =
    case model.dialog of
        Nothing ->
            none

        Just dialog ->
            Element.map InDialog <|
                el [ width fill, height fill, Background.color scrim ]
                    (column
                        [ centerX
                        , centerY
                        , width (px 560)
                        , Background.color white
                        , padding 24
                        , spacing 16
                        , Border.rounded 6
                        , onKey "Escape" CloseDialog
                        , htmlAttribute (Html.Attributes.attribute "role" "dialog")
                        , htmlAttribute (Html.Attributes.attribute "aria-modal" "true")
                        ]
                        (case dialog.body of
                            SignInDialog d ->
                                signInBody model.gitHub dialog.progress d.token

                            AboutTab db body ->
                                dialogBody model.gitHub (Dict.get db model.tabs) dialog.progress body
                        )
                    )


usersSummary : String -> Maybe (List T.User) -> String -> Element DialogMsg
usersSummary name users consequence =
    case users of
        Nothing ->
            el [ Font.color grey ] (text ("Finding the schemas that use " ++ name ++ "…"))

        Just [] ->
            el [ Font.color grey ] (text ("No schema uses " ++ name ++ "."))

        Just us ->
            column [ spacing 6, width fill ]
                [ paragraph []
                    [ text
                        (String.fromInt (List.length us)
                            ++ (if List.length us == 1 then
                                    " schema uses "

                                else
                                    " schemas use "
                               )
                            ++ name
                            ++ "; "
                            ++ consequence
                        )
                    ]
                , column [ spacing 4, height (shrink |> maximum 220), scrollbarY, width fill ]
                    (List.map (\u -> row [ spacing 8 ] [ text u.name, el [ Font.color grey, Font.size 12 ] (text (relationLabel u.relation)), kindTag u.kind ]) us)
                ]


refusal : Progress -> Maybe String
refusal progress =
    case progress of
        Refused why ->
            Just why

        _ ->
            Nothing


{-| Why the last try was refused, and the buttons -}
footer : Progress -> List (Element DialogMsg) -> List (Element DialogMsg)
footer progress buttons =
    [ dialogError (refusal progress), row [ spacing 8, alignRight ] buttons ]


{-| Closes a form sent to GitHub: Cancel, until it is sent. Then closing does not stop it. -}
closeButton : Progress -> Element DialogMsg
closeButton progress =
    button []
        CloseDialog
        (if progress == Sending then
            "Close"

         else
            "Cancel"
        )


{-| The footer of a form sent to GitHub, which takes a while: waiting shows in place of the
button until the answer comes -}
sendFooter : Progress -> { waiting : String, msg : DialogMsg, label : String } -> List (Element DialogMsg)
sendFooter progress { waiting, msg, label } =
    footer progress
        [ closeButton progress
        , if progress == Sending then
            el [ paddingXY 12 6, Font.color grey ] (text waiting)

          else
            primaryButton msg label
        ]


signInBody : GitHubInfo -> Progress -> String -> List (Element DialogMsg)
signInBody gitHub progress token =
    let
        small =
            paragraph [ Font.color grey, Font.size 12 ]
    in
    el [ Font.size 16, Font.semiBold ] (text "Sign in to GitHub")
        :: (if gitHub.signIn then
                [ paragraph [] [ text "GitHub asks you, in a window of its own, to let the editor save branches and open pull requests for you." ]
                , row [ spacing 12 ]
                    [ primaryButton SignInWithGitHub "Continue with GitHub"
                    , if progress == Sending && String.trim token == "" then
                        el [ Font.color grey ] (text "Waiting for GitHub…")

                      else
                        none
                    ]
                , small [ text "This gives it access to all your public repositories, not only the taxonomy's. You stay signed in, in every tab, until you sign out or close the browser." ]
                , el [ Border.widthEach { top = 1, right = 0, bottom = 0, left = 0 }, Border.color line, paddingEach { top = 12, right = 0, bottom = 0, left = 0 }, width fill ]
                    (text "Or paste a personal access token.")
                , small [ text "The editor keeps it for this browser tab only: it is gone when you close the tab or sign out." ]
                ]

            else
                [ paragraph []
                    [ text "Paste a personal access token. The editor keeps it for this browser tab only: it is gone when you close the tab or sign out." ]
                ]
           )
        ++ [ small
                [ text ("A fine-grained token needs access to " ++ gitHub.taxonomyRepo ++ ", or to your fork of it, with Contents and Pull requests set to Read and write. A classic token needs the public_repo scope. ")
                , newTabLink [ Font.color linkBlue ] { url = "https://github.com/settings/personal-access-tokens/new", label = text "Create a token on GitHub" }
                ]
           , Input.currentPassword [ paddingXY 8 6, htmlAttribute (Html.Attributes.autofocus (not gitHub.signIn)), htmlAttribute (Html.Attributes.id "github-token"), onKey "Enter" SignIn ]
                { onChange = SetToken, text = token, placeholder = Just (Input.placeholder [] (text "github_pat_…")), label = Input.labelAbove [ Font.color grey, Font.size 12 ] (text "Token"), show = False }
           ]
        ++ (if progress == Sending && String.trim token == "" then
                [ row [ alignRight ] [ closeButton progress ] ]

            else
                sendFooter progress { waiting = "Checking…", msg = SignIn, label = "Sign in" }
           )


dialogBody : GitHubInfo -> Maybe Tab -> Progress -> TabDialog -> List (Element DialogMsg)
dialogBody gitHub tab progress dialog =
    let
        ws =
            Maybe.andThen workspaceOf tab
    in
    case dialog of
        RenameDialog d ->
            [ el [ Font.size 16, Font.semiBold ] (text ("Rename " ++ d.name))
            , Input.text [ paddingXY 8 6, htmlAttribute (Html.Attributes.autofocus True), onKey "Enter" ConfirmDialog ]
                { onChange = DialogText, text = d.text, placeholder = Nothing, label = Input.labelAbove [ Font.color grey, Font.size 12 ] (text "New name") }
            , usersSummary d.name d.users "they will refer to the new name."
            , if d.kind == "item_type" then
                none

              else
                paragraph [ Font.size 12, Font.color amber ]
                    [ text "Property names equal schema names, so every document that uses this one as a key must change too: a breaking change." ]
            ]
                ++ footer progress [ button [] CloseDialog "Cancel", primaryButton ConfirmDialog "Rename" ]

        DeleteDialog d ->
            [ el [ Font.size 16, Font.semiBold ] (text ("Delete " ++ d.name ++ "?"))
            , usersSummary d.name d.users "their references to it are removed too."
            , paragraph [ Font.color grey, Font.size 12 ] [ text "Undo brings it back with its references." ]
            ]
                ++ footer progress [ button [] CloseDialog "Cancel", button [ Background.color red, Font.color white, Border.color red ] ConfirmDialog "Delete" ]

        SavedDialog saved ->
            [ el [ Font.size 16, Font.semiBold ] (text "Saved to GitHub")
            , paragraph []
                [ text "Committed to "
                , newTabLink [ Font.color linkBlue, htmlAttribute (Html.Attributes.id "saved-branch-link") ] { url = saved.url, label = text saved.branch }
                , text (" in " ++ saved.repo ++ ".")
                , case Maybe.andThen (.saved >> .pull) ws of
                    Just pr ->
                        text (" Pull request #" ++ String.fromInt pr.number ++ " has the commit.")

                    Nothing ->
                        text " No pull request is open for it yet."
                ]
            , if saved.theirs > 0 then
                paragraph [ htmlAttribute (Html.Attributes.id "saved-theirs") ]
                    [ text
                        ("Your changes were made on the taxonomy's default branch as it is now, which had "
                            ++ (if saved.theirs == 1 then
                                    "one newer change. It is"

                                else
                                    thousands saved.theirs ++ " newer changes. They are"
                               )
                            ++ " in this workspace now too."
                        )
                    ]

              else
                none
            , row [ spacing 8, alignRight ]
                (case Maybe.andThen (.saved >> .pull) ws of
                    Just _ ->
                        [ primaryButton CloseDialog "Done" ]

                    Nothing ->
                        [ button [] CloseDialog "Done", primaryButton (OpenPullDialog saved.message) "Open a pull request…" ]
                )
            ]

        SaveDialog d ->
            let
                onto =
                    Maybe.andThen (.saved >> commitsOnto gitHub) ws

                newBranchField =
                    Input.text [ paddingXY 8 6, htmlAttribute (Html.Attributes.id "save-branch") ]
                        { onChange = SetSaveBranch, text = d.branch, placeholder = Nothing, label = Input.labelAbove [ Font.color grey, Font.size 12 ] (text "New branch") }
            in
            [ el [ Font.size 16, Font.semiBold ] (text "Save to GitHub")
            , paragraph []
                [ text
                    ("The workspace is committed as Master-OB-OpenAPI.yaml"
                        ++ (if d.onto && onto /= Nothing then
                                "."

                            else
                                (", on a new branch in " ++ gitHub.taxonomyRepo ++ " if you can write to it, or else in your fork.")
                           )
                        ++ (if Maybe.andThen (.saved >> .pull) ws /= Nothing then
                                ""

                            else
                                " No pull request is opened; that is a step of its own."
                           )
                    )
                ]
            , case Maybe.map .source tab of
                Just (Local _) ->
                    paragraph [ Font.color amber, htmlAttribute (Html.Attributes.id "save-whole") ]
                        [ text "This file came from your computer, so the editor cannot tell what is new in it. The branch will hold exactly this file: anything on the default branch that it lacks is removed. Compare it with the default branch first to see the difference." ]

                _ ->
                    none
            , case onto of
                Just b ->
                    Input.radio [ spacing 8, htmlAttribute (Html.Attributes.id "save-onto") ]
                        { onChange = SetSaveOnto
                        , selected = Just d.onto
                        , label = Input.labelHidden "Where to commit"
                        , options =
                            [ Input.option True (text ("Commit to " ++ b.branch ++ " in " ++ b.repo))
                            , Input.option False (text "Commit to a new branch")
                            ]
                        }

                Nothing ->
                    none
            , if d.onto && onto /= Nothing then
                none

              else
                newBranchField
            , Input.text [ paddingXY 8 6, htmlAttribute (Html.Attributes.id "save-message"), onKey "Enter" SaveToGitHub ]
                { onChange = SetSaveMessage, text = d.message, placeholder = Nothing, label = Input.labelAbove [ Font.color grey, Font.size 12 ] (text "Commit message") }
            ]
                ++ sendFooter progress { waiting = "Saving…", msg = SaveToGitHub, label = "Save" }

        PullDialog d ->
            let
                b =
                    Maybe.andThen (.saved >> .branch) ws
            in
            [ el [ Font.size 16, Font.semiBold ] (text "Open a pull request")
            , paragraph []
                [ text
                    ("A pull request from "
                        ++ (Maybe.map (\x -> x.branch ++ " in " ++ x.repo) b |> Maybe.withDefault "this branch")
                        ++ " into "
                        ++ gitHub.taxonomyRepo
                        ++ "'s default branch. Its description is the change log since the branch left it. Later saves to the branch become part of it."
                    )
                ]
            , Input.text [ paddingXY 8 6, htmlAttribute (Html.Attributes.id "pull-title"), htmlAttribute (Html.Attributes.autofocus True), onKey "Enter" CreatePull ]
                { onChange = SetPullTitle, text = d.title, placeholder = Nothing, label = Input.labelAbove [ Font.color grey, Font.size 12 ] (text "Title") }
            ]
                ++ sendFooter progress { waiting = "Opening…", msg = CreatePull, label = "Open pull request" }

        ReviewDialog d ->
            let
                approve =
                    d.review == Request.Approve
            in
            [ el [ Font.size 16, Font.semiBold ] (text (if approve then "Approve" else "Request changes"))
            , Input.multiline [ height (px 120), htmlAttribute (Html.Attributes.id "review-body"), htmlAttribute (Html.Attributes.autofocus True) ]
                { onChange = SetReviewBody
                , text = d.body
                , placeholder = Nothing
                , label = Input.labelAbove [ Font.color grey, Font.size 12 ] (text (if approve then "Comment (optional)" else "What should change"))
                , spellcheck = True
                }
            ]
                ++ sendFooter progress { waiting = "Sending…", msg = SubmitReview, label = (if approve then "Approve" else "Request changes") }

        MergeDialog ->
            case Maybe.andThen (.saved >> .pull) ws of
                Just pr ->
                    [ el [ Font.size 16, Font.semiBold ] (text ("Merge pull request #" ++ String.fromInt pr.number ++ "?"))
                    , paragraph []
                        [ text
                            ("It merges "
                                ++ (Maybe.andThen (.saved >> .origin) ws |> Maybe.map (\o -> String.left 7 o.commit) |> Maybe.withDefault "the head")
                                ++ ", the commit open here, into "
                                ++ pr.baseRef
                                ++ ". If the branch has moved on since, GitHub refuses."
                                ++ (if Maybe.map (.changes >> .unsaved) ws |> Maybe.withDefault 0 |> (<) 0 then
                                        " Changes not saved here are not part of it."

                                    else
                                        ""
                                   )
                            )
                        ]
                    ]
                        ++ sendFooter progress { waiting = "Merging…", msg = MergePull, label = "Merge" }

                Nothing ->
                    [ button [] CloseDialog "Close" ]

        CloseWorkspaceDialog d ->
            [ el [ Font.size 16, Font.semiBold ] (text ("Close " ++ d.title ++ "?"))
            , paragraph []
                [ text
                    ("Its "
                        ++ String.fromInt d.changes
                        ++ (if d.changes == 1 then
                                " change is only in this browser tab, and closing drops it. Export YAML first to keep it."

                            else
                                " changes are only in this browser tab, and closing drops them. Export YAML first to keep them."
                           )
                    )
                ]
            , row [ spacing 8, alignRight ] [ button [] CloseDialog "Cancel", button [ Background.color red, Font.color white, Border.color red ] ConfirmDialog "Close" ]
            ]

        NewDialog d ->
            let
                childLabel =
                    case d.kind of
                        "element" ->
                            Just "Item types: one basic item type (StringItemType, NumberItemType, …), and any others"

                        "item_type" ->
                            Just "Composes"

                        "array" ->
                            Just "Array of"

                        _ ->
                            Nothing
            in
            [ el [ Font.size 16, Font.semiBold ] (text "New schema")
            , Input.radioRow [ spacing 16 ]
                { onChange = NewKind
                , selected = Just d.kind
                , label = Input.labelAbove [ Font.color grey, Font.size 12, paddingXY 0 4 ] (text "Kind")
                , options = List.map (\k -> Input.option k (text (kindLabel k))) [ "element", "object", "array", "item_type" ]
                }
            , Input.text [ paddingXY 8 6, htmlAttribute (Html.Attributes.autofocus True) ]
                { onChange = DialogText, text = d.name, placeholder = Nothing, label = Input.labelAbove [ Font.color grey, Font.size 12 ] (text "Name") }
            , case childLabel of
                Just label ->
                    column [ spacing 8, width fill ]
                        [ if d.kind == "array" then
                            itemsAreChoice (List.length d.children) d.itemsAre NewItemsAre

                          else
                            none
                        , el [ Font.color grey, Font.size 12 ] (text label)
                        , wrappedRow [ spacing 6 ]
                            (List.map
                                (\c -> row [ spacing 4, paddingXY 6 4, Border.rounded 4, Background.color hairline ] [ text c, closeMark ("Remove " ++ c) (NewRemoveChild c) ])
                                d.children
                            )
                        , Input.text [ paddingXY 8 6 ]
                            { onChange = NewQuery, text = d.query, placeholder = Just (Input.placeholder [] (text "Type part of a name")), label = Input.labelHidden "Find" }
                        , column (suggestionBox "new-options" NewSuggestionsScrolled)
                            (List.map
                                (\( n, k ) ->
                                    row [ width fill, spacing 8, paddingXY 4 4, pointer, mouseOver [ Background.color wash ], Events.onClick (NewAddChild n), kindTitle k ]
                                        [ text n
                                        , mixedKindTag d.suggestions k
                                        , -- the text stays after a pick, so the ones chosen are marked
                                          if List.member n d.children then
                                            el [ alignRight, Font.color grey, Font.size 12 ] (text "✓ chosen")

                                          else
                                            none
                                        ]
                                )
                                d.suggestions
                            )
                        ]

                Nothing ->
                    none
            , if d.kind == "item_type" && List.isEmpty d.children then
                column [ spacing 8, width fill, htmlAttribute (Html.Attributes.id "new-primitive") ]
                    [ el [ Font.color grey, Font.size 12 ] (text "Or its first primitive, when it composes nothing")
                    , Input.radioRow [ spacing 12, Font.size 12 ]
                        { onChange = NewPrimitive
                        , selected = d.primitive
                        , label = Input.labelHidden "First primitive"
                        , options = List.map (\p -> Input.option p (text p)) T.primitiveProps
                        }
                    ]

              else
                none
            ]
                ++ footer progress [ button [] CloseDialog "Cancel", primaryButton ConfirmDialog "Create" ]
