module Update.Dialog exposing (update)

{-| What each dialog message does: opening the dialogs, filling them in and sending them.
View.Dialog shows them.
-}

import Dialogs exposing (changeDialog, commitsOnto, newRelation, setNew, setProgress, showDialog)
import Dict
import Edit exposing (Relation(..))
import Fields exposing (firstPrimitive, toProperty, usualPrimitive)
import Model exposing (..)
import Query
import Request exposing (Request)
import Requests exposing (andThen, applyEdit, closeWorkspace, isPending, query, send, stamp)
import Suggest exposing (moreSuggestions, suggest)
import Task
import Time


update : DialogMsg -> Model -> ( Model, Cmd Msg )
update msg model =
    case msg of
        OpenSignIn ->
            ( showDialog (SignInDialog { token = "", andThen = Nothing }) model, Cmd.none )

        SetToken token ->
            ( setToken token model, Cmd.none )

        SignIn ->
            case Maybe.map .body model.dialog of
                Just (SignInDialog d) ->
                    if String.trim d.token == "" then
                        refuse "Paste a token first." model

                    else
                        sendDialog PSignIn (Request.SignIn d.token) model

                _ ->
                    ( model, Cmd.none )

        -- asked again, it opens another window, for when the first was closed
        SignInWithGitHub ->
            send PGitHubSignIn Request.SignInWithGitHub (setProgress Sending model)

        OpenSave ->
            signedIn OpenSave (\m -> ( m, Task.perform (InDialog << SaveFormAt) Time.now )) model

        SaveFormAt now ->
            onCurrent
                (\db _ ws m ->
                    ( m
                        |> showDialog
                            (AboutTab db
                                (SaveDialog
                                    { onto = commitsOnto m.gitHub ws.saved /= Nothing
                                    , branch = "taxonomy-edits-" ++ stamp now
                                    , message =
                                        case Maybe.map .log ws.changes.own of
                                            Just [ only ] ->
                                                only

                                            _ ->
                                                "Update the taxonomy"
                                    }
                                )
                            )
                        |> (if isPending db isSave m then
                                -- one whose dialog was closed is still running
                                setProgress Sending

                            else
                                identity
                           )
                    , Cmd.none
                    )
                )
                model

        SetSaveOnto onto ->
            editSave (\d -> { d | onto = onto }) model

        SetSaveBranch branch ->
            editSave (\d -> { d | branch = branch }) model

        SetSaveMessage message ->
            editSave (\d -> { d | message = message }) model

        SaveToGitHub ->
            case Maybe.map .body model.dialog of
                Just (AboutTab db (SaveDialog d)) ->
                    if (not d.onto && String.trim d.branch == "") || String.trim d.message == "" then
                        refuse "The branch and the commit message cannot be empty." model

                    else if isPending db isSave model then
                        ( model, Cmd.none )

                    else
                        sendDialog (InTab db (PSave { onto = d.onto }))
                            (Request.About db
                                (Request.Save
                                    (if d.onto then
                                        Request.ItsOwn

                                     else
                                        Request.New d.branch
                                    )
                                    { message = d.message }
                                )
                            )
                            model

                _ ->
                    ( model, Cmd.none )

        OpenPullDialog title ->
            signedIn (OpenPullDialog title)
                (onCurrent (\db _ _ m -> ( showDialog (AboutTab db (PullDialog { title = title })) m, Cmd.none )))
                model

        SetPullTitle title ->
            editDialog
                (\dialog ->
                    case dialog of
                        PullDialog d ->
                            PullDialog { d | title = title }

                        _ ->
                            dialog
                )
                model

        CreatePull ->
            case Maybe.map .body model.dialog of
                Just (AboutTab db (PullDialog d)) ->
                    if String.trim d.title == "" then
                        refuse "The title cannot be empty." model

                    else
                        sendDialog (InTab db POpenPull) (Request.About db (Request.OpenPull d.title)) model

                _ ->
                    ( model, Cmd.none )

        OpenReview review ->
            signedIn (OpenReview review)
                (onCurrent (\db _ _ m -> ( showDialog (AboutTab db (ReviewDialog { review = review, body = "" })) m, Cmd.none )))
                model

        SetReviewBody body ->
            editDialog
                (\dialog ->
                    case dialog of
                        ReviewDialog d ->
                            ReviewDialog { d | body = body }

                        _ ->
                            dialog
                )
                model

        SubmitReview ->
            case Maybe.map .body model.dialog of
                Just (AboutTab db (ReviewDialog d)) ->
                    if d.review == Request.RequestChanges && String.trim d.body == "" then
                        refuse "Say what should change." model

                    else
                        pullAction db (\pull -> Request.Review pull { review = d.review, body = d.body }) model

                _ ->
                    ( model, Cmd.none )

        OpenMerge ->
            onCurrent (\db _ _ m -> ( showDialog (AboutTab db MergeDialog) m, Cmd.none )) model

        MergePull ->
            case Maybe.map .body model.dialog of
                Just (AboutTab db MergeDialog) ->
                    pullAction db Request.Merge model

                _ ->
                    ( model, Cmd.none )

        OpenRename ->
            onHeader
                (\db _ h ->
                    askUsers db h.name (RenameDialog { name = h.name, kind = h.kind, text = h.name, users = Nothing })
                )
                model

        OpenDelete ->
            onHeader (\db _ h -> askUsers db h.name (DeleteDialog { name = h.name, users = Nothing })) model

        OpenNew ->
            onCurrent
                (\db _ _ m ->
                    newSuggestions (showDialog (AboutTab db (NewDialog (newSchema "" "element"))) m)
                )
                model

        DialogText text ->
            editDialog
                (\dialog ->
                    case dialog of
                        RenameDialog d ->
                            RenameDialog { d | text = text }

                        NewDialog d ->
                            NewDialog { d | name = text }

                        _ ->
                            dialog
                )
                model

        NewKind kind ->
            editDialog (setNew (\d -> newSchema d.name kind)) model |> andThen newSuggestions

        NewPrimitive prop ->
            editDialog (setNew (\d -> { d | primitive = Just prop })) model

        NewQuery text ->
            changeDialog (setNew (\d -> { d | query = text })) model |> newSuggestions

        NewSuggestionsScrolled s ->
            moreSuggestions ForNew s model

        NewItemsAre relation ->
            ( changeDialog (setNew (\d -> { d | itemsAre = relation })) model, Cmd.none )

        NewAddChild name ->
            editDialog
                (setNew
                    (\d ->
                        { d
                            | children =
                                -- a second click on a chosen one takes it out
                                if List.member name d.children then
                                    List.filter ((/=) name) d.children

                                else
                                    d.children ++ [ name ]
                        }
                    )
                )
                model

        NewRemoveChild name ->
            ( changeDialog (setNew (\d -> { d | children = List.filter ((/=) name) d.children })) model, Cmd.none )

        ConfirmDialog ->
            case Maybe.map .body model.dialog of
                Just (AboutTab db (RenameDialog d)) ->
                    if d.text == d.name then
                        ( { model | dialog = Nothing }, Cmd.none )

                    else
                        applyEdit db (AfterRename (String.trim d.text)) (Edit.RenameSchema d.name (String.trim d.text)) model

                Just (AboutTab db (DeleteDialog d)) ->
                    applyEdit db AfterDelete (Edit.DeleteSchema d.name) model

                Just (AboutTab db (CloseWorkspaceDialog d)) ->
                    closeWorkspace db { model | dialog = Nothing }

                Just (AboutTab db (NewDialog d)) ->
                    let
                        references =
                            case newRelation d of
                                Just relation ->
                                    List.map (\c -> ( relation, c )) d.children

                                Nothing ->
                                    []

                        name =
                            String.trim d.name

                        create =
                            Edit.CreateSchema { name = name, kind = d.kind, references = references }
                    in
                    applyEdit db
                        (AfterCreate name)
                        (case firstPrimitive d of
                            Just prop ->
                                Edit.Compound [ create, Edit.UpsertItemTypeProperty name (toProperty (usualPrimitive prop)) ]

                            Nothing ->
                                create
                        )
                        model

                _ ->
                    -- the GitHub dialogs send with messages of their own
                    ( model, Cmd.none )

        CloseDialog ->
            ( { model | dialog = Nothing }, Cmd.none )


refuse : String -> Model -> ( Model, Cmd Msg )
refuse why model =
    ( setProgress (Refused why) model, Cmd.none )


{-| The person changed the form: its last refusal no longer holds. One being sent still is. -}
edited : Model -> Model
edited model =
    case Maybe.map .progress model.dialog of
        Just (Refused _) ->
            setProgress NotSent model

        _ ->
            model


{-| The person changes a dialog about a tab -}
editDialog : (TabDialog -> TabDialog) -> Model -> ( Model, Cmd Msg )
editDialog f model =
    ( edited (changeDialog f model), Cmd.none )


setToken : String -> Model -> Model
setToken token model =
    case model.dialog of
        Just dialog ->
            case dialog.body of
                SignInDialog d ->
                    edited { model | dialog = Just { dialog | body = SignInDialog { d | token = token } } }

                AboutTab _ _ ->
                    model

        Nothing ->
            model


{-| The person changes the save form -}
editSave : (SaveForm -> SaveForm) -> Model -> ( Model, Cmd Msg )
editSave f =
    editDialog
        (\dialog ->
            case dialog of
                SaveDialog d ->
                    SaveDialog (f d)

                _ ->
                    dialog
        )


{-| Opens a dialog that needs GitHub, or asks to sign in first and then does what was asked -}
signedIn : DialogMsg -> (Model -> ( Model, Cmd Msg )) -> Model -> ( Model, Cmd Msg )
signedIn msg go model =
    if model.gitHub.user == Nothing then
        ( showDialog (SignInDialog { token = "", andThen = Just msg }) model, Cmd.none )

    else
        go model


{-| Sends the dialog's form to GitHub, once: not again while an answer is on its way -}
sendDialog : Purpose -> Request -> Model -> ( Model, Cmd Msg )
sendDialog purpose request model =
    if List.member purpose (Dict.values model.pending) then
        ( model, Cmd.none )

    else
        send purpose request (setProgress Sending model)


isSave : TabPurpose -> Bool
isSave p =
    case p of
        PSave _ ->
            True

        _ ->
            False


{-| A review or a merge of a tab's pull request -}
pullAction : String -> (Request.PullNumber -> Request.TabRequest) -> Model -> ( Model, Cmd Msg )
pullAction db request model =
    case workspaceIn db model |> Maybe.andThen (.saved >> .pull) of
        Just pr ->
            sendDialog (InTab db PPullAction) (Request.About db (request { repo = pr.repo, number = pr.number })) model

        Nothing ->
            ( model, Cmd.none )


{-| Opens a dialog that says which schemas use one -}
askUsers : String -> String -> TabDialog -> Model -> ( Model, Cmd Msg )
askUsers db name dialog model =
    query PDialogUsers db (Query.Users name) (showDialog (AboutTab db dialog) model)


newSchema : String -> String -> NewSchema
newSchema name kind =
    { kind = kind, name = name, children = [], query = "", suggestions = [], next = Nothing, itemsAre = AllOf, primitive = Nothing }


newSuggestions : Model -> ( Model, Cmd Msg )
newSuggestions model =
    case Maybe.map .body model.dialog of
        Just (AboutTab db (NewDialog d)) ->
            case newRelation d of
                Just relation ->
                    suggest ForNew db d.kind relation "" d.query model

                Nothing ->
                    ( model, Cmd.none )

        _ ->
            ( model, Cmd.none )
