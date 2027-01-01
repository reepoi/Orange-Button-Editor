module View.Changes exposing (changesView)

{-| The Changes view: a workspace's own changes, and comparing with another taxonomy.
-}

import Dict
import Element exposing (..)
import Element.Background as Background
import Element.Border as Border
import Element.Font as Font
import Element.Input as Input
import GitHub exposing (defaultBranchOf, gitHubTitle, sourceTitle, taxonomyOwnerAndName)
import Html.Attributes
import Json.Decode as D
import Json.Encode as E
import Model exposing (..)
import Requests exposing (savingNow)
import Route exposing (Source(..))
import Taxonomy as T exposing (kindLabel)
import View.GitHub exposing (sourceFields)
import View.Palette exposing (..)
import View.Parts exposing (actionLink, button, countedHeading, countedSection, primaryButton, relationLabel, rowAction, section)


{-| The review before saving: the change log, and the edits, any of which can be taken back
with the edits that depend on it. Compared with another taxonomy instead, the edits that
would make the workspace match it, to bring in. -}
changesView : Model -> Tab -> Workspace -> List (Element Msg)
changesView model tab ws =
    let
        p =
            tab.params

        canEdit =
            not (savingNow model)
    in
    [ row [ width fill, spacing 12 ]
        [ el [ Font.size 24, Font.semiBold ]
            (text
                (if p.compare == Nothing then
                    "Changes"

                 else
                    "Compare"
                )
            )
        , el [ alignRight ] (button [] (ShowChanges False) "Close")
        ]
    , compareChooser model tab ws
    ]
        ++ (case p.compare of
                Just other ->
                    comparedView { canEdit = canEdit } tab.title (compareTitle model other) other ws.changes

                Nothing ->
                    ownChangesView { canEdit = canEdit } tab.title ws
           )


{-| Compare with: the workspace's source (its own changes), the taxonomy repository's
default branch, the other open workspaces, or any branch, tag, commit or pull request -}
compareChooser : Model -> Tab -> Workspace -> Element Msg
compareChooser model tab ws =
    let
        p =
            tab.params

        ( owner, repo ) =
            taxonomyOwnerAndName model.gitHub

        defaultBranch =
            GitHub { owner = owner, repo = repo, ref = defaultBranchOf model.gitHub owner repo |> Maybe.withDefault "main" }

        others =
            (defaultBranch :: (Dict.values model.tabs |> List.filter (\x -> workspaceOf x /= Nothing) |> List.map .source))
                ++ (case p.compare of
                        Just c ->
                            [ c ]

                        Nothing ->
                            []
                   )
                |> List.filter ((/=) tab.source)
                |> List.foldl
                    (\src acc ->
                        if List.member src acc then
                            acc

                        else
                            acc ++ [ src ]
                    )
                    []

        selected =
            case ( ws.changes.compareOther, p.compare ) of
                ( True, _ ) ->
                    CompareOther

                ( False, Just c ) ->
                    CompareWith c

                ( False, Nothing ) ->
                    CompareSource
    in
    column [ spacing 8, width fill ]
        [ Input.radio [ spacing 6, Font.size 14, htmlAttribute (Html.Attributes.id "compare-with") ]
            { onChange = ChooseCompare
            , selected = Just selected
            , label = Input.labelAbove [ Font.size 12, Font.color grey, paddingXY 0 4 ] (text "Compare with")
            , options =
                Input.option CompareSource (text "Where it was opened: its own changes")
                    :: List.map (\src -> Input.option (CompareWith src) (text (compareLabel model src))) others
                    ++ [ Input.option CompareOther (text "Another branch, tag, commit or pull request…") ]
            }
        , if ws.changes.compareOther then
            column [ spacing 6, width fill, paddingEach { top = 0, bottom = 0, left = 32, right = 0 } ]
                [ sourceFields CompareForm model.gitHub ws.changes.compareForm "compare" "Compare"
                , paragraph [ Font.color grey, Font.size 12 ]
                    [ text "Paste a link to a GitHub branch into any field to fill all three, or a link to a pull request to compare with it." ]
                ]

          else
            none
        ]


{-| A source's tab, when its file is open -}
openTabOf : Source -> Model -> Maybe Tab
openTabOf source model =
    Dict.get (Route.dbName source) model.tabs
        |> Maybe.andThen
            (\tab ->
                if workspaceOf tab == Nothing then
                    Nothing

                else
                    Just tab
            )


{-| What a comparison is with, in words: an open workspace by its tab's title -}
compareTitle : Model -> Source -> String
compareTitle model src =
    case ( openTabOf src model, src ) of
        ( Just tab, _ ) ->
            tab.title

        ( Nothing, Local _ ) ->
            "a file that is no longer open"

        ( Nothing, Bundled ) ->
            "the bundled file"

        ( Nothing, GitHub g ) ->
            gitHubTitle model.gitHub g ++ " on GitHub"

        ( Nothing, Pull _ ) ->
            "pull request " ++ sourceTitle model.gitHub src


compareLabel : Model -> Source -> String
compareLabel model src =
    if openTabOf src model /= Nothing then
        compareTitle model src ++ " (open)"

    else
        case src of
            GitHub g ->
                if g.owner ++ "/" ++ g.repo == model.gitHub.taxonomyRepo then
                    g.ref ++ " of " ++ model.gitHub.taxonomyRepo

                else
                    compareTitle model src

            _ ->
                compareTitle model src


{-| The edits that would make the workspace match the other taxonomy, with boxes to choose
the ones to bring in -}
comparedView : { canEdit : Bool } -> String -> String -> Source -> ChangesPage -> List (Element Msg)
comparedView { canEdit } own title other page =
    [ fromTo own title
    , paragraph [ Font.color grey ]
        [ text ("The edits that would make " ++ own ++ " match " ++ title ++ ". Untick the ones to leave out; the edits that need one go with it.") ]
    , case page.compareError of
        Just e ->
            paragraph [ Font.color red ] [ text e ]

        Nothing ->
            none
    ]
        ++ (case page.compared of
                Just c ->
                    if c.with /= other then
                        [ el [ Font.color grey ] (text "Comparing…") ]

                    else if List.isEmpty c.changes.edits then
                        [ el [ Font.color grey ] (text ("Nothing to bring in: " ++ own ++ " matches " ++ title ++ ".")) ]

                    else
                        let
                            ticked =
                                List.length c.changes.edits - List.length page.unticked
                        in
                        [ section "Change log"
                            [ column [ spacing 6, width fill ] (List.map (\sentence -> paragraph [] [ text ("• " ++ sentence) ]) c.changes.log)
                            , button [] (CopyLog c.changes.log) "Copy as Markdown"
                            ]
                        , countedSection "Edits" (List.length c.changes.edits)
                            [ row [ spacing 12 ]
                                [ if not canEdit then
                                    none

                                  else if ticked == 0 then
                                    el [ Font.color grey ] (text "No edits ticked.")

                                  else
                                    primaryButton BringIn
                                        ("Bring in "
                                            ++ (if ticked == 1 then
                                                    "1 edit"

                                                else
                                                    String.fromInt ticked ++ " edits"
                                               )
                                        )
                                , el [ Font.size 12, Font.color grey ] (text "This is one edit: Undo takes it back.")
                                ]
                            , column [ width fill, spacing 2 ]
                                (List.indexedMap
                                    (\i e ->
                                        el [ width fill, paddingXY 8 6 ]
                                            (Input.checkbox [ width fill ]
                                                { onChange = \_ -> ToggleCompared i
                                                , icon = Input.defaultCheckbox
                                                , checked = not (List.member i page.unticked)
                                                , label = Input.labelRight [ width fill ] (paragraph [] [ text (describeEdit e) ])
                                                }
                                            )
                                    )
                                    c.changes.edits
                                )
                            ]
                        ]

                Nothing ->
                    if page.compareError == Nothing then
                        [ el [ Font.color grey ] (text "Comparing…") ]

                    else
                        []
           )


{-| Which way a list of edits goes: what it starts from, and what applying them all gives.
Its own changes run from its source to the workspace; a comparison from the workspace to
the other side, since those are the edits Bring in applies here. -}
fromTo : String -> String -> Element Msg
fromTo from to =
    paragraph [ Font.size 16, htmlAttribute (Html.Attributes.id "diff-direction") ]
        [ el [ Font.color grey ] (text "From ")
        , el [ Font.semiBold ] (text from)
        , el [ Font.color grey ] (text " → to ")
        , el [ Font.semiBold ] (text to)
        ]


{-| The workspace's own changes, since it was opened -}
ownChangesView : { canEdit : Bool } -> String -> Workspace -> List (Element Msg)
ownChangesView { canEdit } title ws =
    [ fromTo
        (case ( ws.saved.pull, ws.saved.baseUnreadable ) of
            ( Just pr, False ) ->
                "where its branch left " ++ pr.baseRef

            _ ->
                "where it was opened"
        )
        title
    , case ws.changes.error of
        Just e ->
            paragraph [ Font.color red ] [ text e ]

        Nothing ->
            none
    ]
        ++ (case ws.changes.own of
                Nothing ->
                    [ el [ Font.color grey ] (text "Comparing…") ]

                Just c ->
                    if List.isEmpty c.edits then
                        [ el [ Font.color grey ] (text "No changes.") ]

                    else
                        [ section "Change log"
                            [ column [ spacing 6, width fill ] (List.map (\sentence -> paragraph [] [ text ("• " ++ sentence) ]) c.log)
                            , button [] (CopyLog c.log) "Copy as Markdown"
                            ]
                        , let
                            shown =
                                ws.changes.showEdits || ws.changes.confirmRevert /= Nothing
                          in
                          -- the log says it for the reader; the edits, one by one, are for taking one back
                          column [ width fill, spacing 8 ]
                            [ row [ spacing 12 ]
                                [ countedHeading "Edits" (List.length c.edits)
                                , if ws.changes.confirmRevert /= Nothing then
                                    none

                                  else if shown then
                                    actionLink linkBlue (ShowEdits False) "Hide"

                                  else
                                    actionLink linkBlue (ShowEdits True) "Show, to take one back"
                                ]
                            , if shown then
                                editsList { canEdit = canEdit } ws.changes.confirmRevert c

                              else
                                none
                            ]
                        ]
           )


{-| The workspace's own edits, each of which can be taken back with those that need it -}
editsList : { canEdit : Bool } -> Maybe (List Int) -> Changes -> Element Msg
editsList { canEdit } confirmRevert c =
    column [ width fill, spacing 8 ]
      [ case ( canEdit, confirmRevert ) of
          ( True, Just indexes ) ->
              column [ spacing 8, padding 12, width fill, Border.width 1, Border.color amber, Border.rounded 6 ]
                  [ paragraph []
                      [ text
                          (if List.length indexes == 1 then
                              "Take back the highlighted edit?"

                           else
                              "Take back the " ++ String.fromInt (List.length indexes) ++ " highlighted edits? The others depend on the one you chose."
                          )
                      ]
                  , paragraph [ Font.size 12, Font.color grey ] [ text "This is one edit: Undo brings them back." ]
                  , row [ spacing 8 ] [ button [] CancelRevert "Cancel", primaryButton ConfirmRevert "Take back" ]
                  ]

          _ ->
              none
      , column [ width fill, spacing 2 ]
          (List.indexedMap
              (\i e ->
                  let
                      marked =
                          Maybe.map (List.member i) confirmRevert |> Maybe.withDefault False
                  in
                  row
                      [ width fill
                      , spacing 12
                      , paddingXY 8 6
                      , Border.rounded 4
                      , htmlAttribute (Html.Attributes.class "ruled-row")
                      , Background.color
                          (if marked then
                              orangeTint
                           else
                              white
                          )
                      ]
                      [ paragraph [ width fill ] [ text (describeEdit e) ]
                      , if canEdit then
                          rowAction red (AskRevert i) "Take back"

                        else
                          none
                      ]
              )
              c.edits
          )
      ]


{-| One edit of a diff in words. Diff edits name schemas. -}
describeEdit : D.Value -> String
describeEdit e =
    let
        str k =
            D.decodeValue (D.field k D.string) e |> Result.withDefault ""

        at path =
            D.decodeValue (D.at path D.string) e |> Result.withDefault ""

        constAt path =
            D.decodeValue (D.at path D.value) e |> Result.map (\v -> T.showConst (E.encode 0 v)) |> Result.withDefault ""

        quote t =
            if String.length t > 80 then
                "\u{201C}" ++ String.left 80 t ++ "…\u{201D}"

            else
                "\u{201C}" ++ t ++ "\u{201D}"

        reference verb =
            verb ++ " " ++ str "child" ++ " " ++ (if verb == "Add" then "to" else "from") ++ " " ++ str "parent" ++ " (" ++ relationLabel (str "relation") ++ ")"
    in
    case str "tag" of
        "CreateSchema" ->
            let
                refs =
                    D.decodeValue (D.field "references" (D.list (D.field "child" D.string))) e |> Result.withDefault []
            in
            "Create the " ++ kindLabel (str "kind") ++ " " ++ str "name" ++ (if List.isEmpty refs then "" else ", composing " ++ String.join ", " refs)

        "RenameSchema" ->
            "Rename " ++ str "id" ++ " to " ++ str "name"

        "DeleteSchema" ->
            "Delete " ++ str "id"

        "SetDescription" ->
            "Describe " ++ str "id" ++ ": " ++ quote (str "text")

        "SetUsageTips" ->
            "Usage tips of " ++ str "id" ++ ": " ++ quote (str "text")

        "SetDeprecated" ->
            if D.decodeValue (D.field "deprecated" D.bool) e == Ok True then
                "Deprecate " ++ str "id"

            else
                "No longer deprecate " ++ str "id"

        "AddReference" ->
            reference "Add"

        "RemoveReference" ->
            reference "Remove"

        "SetRelation" ->
            "Make " ++ str "parent" ++ "'s " ++ relationLabel (str "from") ++ " " ++ relationLabel (str "to")

        "UpsertItemTypeProperty" ->
            "Declare " ++ at [ "property", "prop" ] ++ " on " ++ str "id" ++ " as " ++ at [ "property", "json_type" ]

        "RemoveItemTypeProperty" ->
            "Remove " ++ str "prop" ++ " from " ++ str "id"

        "UpsertEnumConst" ->
            "Enumeration constant " ++ constAt [ "constant", "const" ] ++ " of " ++ str "id" ++ "'s " ++ at [ "constant", "field" ] ++ ": " ++ quote (at [ "constant", "title" ])

        "RemoveEnumConst" ->
            "Remove enumeration constant " ++ constAt [ "const" ] ++ " from " ++ str "id" ++ "'s " ++ str "field"

        "UpsertEnumConstProp" ->
            "When " ++ str "id" ++ "'s " ++ str "field" ++ " is " ++ constAt [ "const" ] ++ ", constrain " ++ at [ "constraint", "prop" ]

        "RemoveEnumConstProp" ->
            "When " ++ str "id" ++ "'s " ++ str "field" ++ " is " ++ constAt [ "const" ] ++ ", stop constraining " ++ str "prop"

        tag ->
            tag
