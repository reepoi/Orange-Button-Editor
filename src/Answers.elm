module Answers exposing (changeLogMarkdown, respond, searchLabel, setUser, userChanged)

{-| What each answer from the bridge does.
-}

import Answer
import Browser.Dom as Dom
import Dialogs exposing (changeDialog, closeDialogOf, setProgress, showDialog)
import Dict exposing (Dict)
import Json.Decode as D
import Json.Encode as E
import Model exposing (..)
import Requests exposing (andThen, forget, load, loadPulls, moveWorkspace, refresh, refreshList, refreshPull, requestChanges, requestCompare, setParamsOf, settle)
import Route exposing (SchemaTab(..), Source(..))
import Search
import Set
import Suggest exposing (suggestionsArrived, suggestionsDecoder)
import Task
import Taxonomy as T
import Update.Dialog as Dialog


capitalize : String -> String
capitalize s =
    String.toUpper (String.left 1 s) ++ String.dropLeft 1 s


{-| Where a rejected edit's reason shows: under its field, in its dialog or picker, or at
the top, as when the schema it was made on is no longer shown. Nothing was applied, so there
is nothing to undo. -}
rejected : String -> After -> String -> Model -> Model
rejected db after err model =
    let
        atTop =
            { model | error = Just err }

        onPage name f =
            if (workspaceIn db model |> Maybe.andThen .schema |> Maybe.map .name) == Just name then
                setSchema db f model

            else
                { model | error = Just (name ++ " was not changed: " ++ err) }

        inDialog =
            if sentByDialog db (PApply after) model then
                setProgress (Refused err) model

            else
                atTop
    in
    case after of
        AfterDraft name key ->
            onPage name (\s -> { s | drafts = Dict.update key (Maybe.map (\d -> { d | error = Just err })) s.drafts })

        AfterNewEnumConst name field ->
            onPage name
                (\s ->
                    { s
                        | drafts =
                            Dict.update (fieldKey (FNewConst field))
                                (\d -> Just { text = Maybe.withDefault "" (Maybe.map .text d), error = Just err })
                                s.drafts
                    }
                )

        AfterPicker name ->
            onPage name (\s -> { s | picker = Maybe.map (\p -> { p | error = Just err }) s.picker })

        AfterConstraint name ->
            onPage name (\s -> { s | constraintForm = Maybe.map (\f -> { f | error = Just err }) s.constraintForm })

        AfterRevert ->
            setChanges db (\c -> { c | error = Just err }) model

        AfterBringIn ->
            setChanges db (\c -> { c | compareError = Just err }) model

        AfterPlain ->
            atTop

        AfterRename _ ->
            inDialog

        AfterDelete ->
            inDialog

        AfterCreate _ ->
            inDialog


{-| An edit went in: the tab it was made in shows it, and its markers and counts follow -}
applied : String -> After -> D.Value -> Model -> ( Model, Cmd Msg )
applied db after value model =
    let
        updated =
            recheck db value model

        onPage name f =
            refresh db
                (setSchema db
                    (\s ->
                        if s.name == name then
                            f s

                        else
                            s
                    )
                    updated
                )

        -- the schema gone to is loaded as the params change to it; when it was selected already,
        -- as one is that was not there, it is loaded again
        go push change =
            let
                stays =
                    Dict.get db model.tabs |> Maybe.map (\tab -> (change tab.params).selected == tab.params.selected)
            in
            closeDialogOf db updated
                |> (if stays == Just True then
                        refresh db

                    else
                        refreshList db
                   )
                |> andThen (setParamsOf db push change)
    in
    (case after of
        AfterDraft name key ->
            onPage name
                (\s ->
                    case Dict.get key s.drafts of
                        Just d ->
                            { s | settling = ( key, d.text ) :: s.settling }

                        Nothing ->
                            s
                )

        AfterNewEnumConst name field ->
            onPage name (\s -> List.foldl dropDraft s [ FNewConst field, FNewTitle field, FNewDescription field ])

        AfterPicker name ->
            onPage name (\s -> { s | picker = Nothing })

        AfterConstraint name ->
            onPage name (\s -> { s | constraintForm = Nothing })

        AfterRename name ->
            go False (\p -> { p | selected = Just name })

        AfterDelete ->
            go False (\p -> { p | selected = Nothing })

        AfterCreate name ->
            go True (\p -> { p | selected = Just name, tab = Details })

        AfterPlain ->
            refresh db updated

        AfterRevert ->
            refresh db (setChanges db (\c -> { c | confirmRevert = Nothing }) updated)

        AfterBringIn ->
            refresh db (setChanges db (\c -> { c | unticked = [], compareError = Nothing }) updated)
    )
        -- the markers and the changed filter follow the changes, and a comparison follows both
        |> andThen (requestChanges db)
        |> andThen (requestCompare db)


{-| The workspace's problems and history, as an answer that changed it says they are now. The
change was made even when they cannot be read. -}
recheck : String -> D.Value -> Model -> Model
recheck db value model =
    case Answer.read Answer.state value of
        Ok state ->
            setWorkspace db (\ws -> { ws | problems = problemsByName state.problems, history = state.history }) model

        Err why ->
            { model | error = Just ("The change was made, but the problems and undo shown may be out of date. " ++ why) }


{-| Acts on the bridge's answer to a request. Signing in goes on to what asked for it, so this
takes the app's update to run that with -}
respond : Purpose -> String -> D.Value -> Model -> ( Model, Cmd Msg )
respond purpose tag value model =
    let
        err =
            D.decodeValue (D.field "error" D.string) value |> Result.withDefault "The request failed"
    in
    if tag == "Nothing" then
        ( model, Cmd.none )

    else
        case ( purpose, tag == "Failed" ) of
            ( InTab db p, True ) ->
                ( failedInTab db p err model |> settle db, Cmd.none )

            ( InTab db p, False ) ->
                answeredInTab db p value model |> Tuple.mapFirst (settle db)

            ( _, True ) ->
                ( failed purpose err model, Cmd.none )

            ( _, False ) ->
                answered purpose value model


failed : Purpose -> String -> Model -> Model
failed purpose err model =
    let
        gitHub =
            model.gitHub
    in
    case purpose of
        PForks ->
            -- suggestions are a help: without them the fields still take any text, and entering
            -- one asks again
            model

        PRefs _ ->
            model

        PPulls ->
            { model | gitHub = { gitHub | pulls = Just (Err err) } }

        PSignIn ->
            case Maybe.map .body model.dialog of
                Just (SignInDialog _) ->
                    setProgress (Refused err) model

                _ ->
                    { model | error = Just err }

        _ ->
            { model | status = Nothing, error = Just err }


{-| A request about a tab failed: the reason shows where what was asked for would -}
failedInTab : String -> TabPurpose -> String -> Model -> Model
failedInTab db purpose err model =
    let
        -- in the dialog that sent it, if it is still open
        inDialog why =
            if sentByDialog db purpose model then
                setProgress (Refused err) model

            else
                { model | error = Just why }
    in
    case purpose of
        POpen ->
            setTab db (\tab -> { tab | file = CouldNotOpen err }) model

        PListPage ->
            setList db
                (\l ->
                    if l.state == Replacing then
                        -- a failed search shows no rows from the one before
                        { l | rows = [], count = Nothing, state = ListFailed err }

                    else
                        { l | state = ListFailed err }
                )
                model

        PListRefresh ->
            setList db (\l -> { l | state = ListFailed err }) model

        PListCount ->
            -- the page's query, which has the same condition, fails too and says why
            model

        PExample ->
            setSchema db
                (\s ->
                    let
                        example =
                            s.example
                    in
                    { s | example = { example | error = Just err } }
                )
                model

        PDefinition ->
            setSchema db
                (\s ->
                    let
                        definition =
                            s.definition
                    in
                    { s | definition = { definition | error = Just err } }
                )
                model

        PApply after ->
            rejected db after (capitalize err) model

        PChanges ->
            setChanges db (\c -> { c | error = Just err }) model

        PCompare _ ->
            setChanges db (\c -> { c | compareError = Just err }) model

        PSave _ ->
            inDialog ("Could not save to GitHub: " ++ err)

        POpenPull ->
            inDialog ("Could not open the pull request: " ++ err)

        PPullAction ->
            inDialog err

        _ ->
            { model | status = Nothing, error = Just err }


{-| Whether two lists hold the same edits, so an index into either means the same one -}
sameEdits : Changes -> Changes -> Bool
sameEdits a b =
    List.map (E.encode 0) a.edits == List.map (E.encode 0) b.edits


{-| Whether the dialog on screen is the one that sent a request about this tab -}
sentByDialog : String -> TabPurpose -> Model -> Bool
sentByDialog db purpose model =
    case Maybe.map .body model.dialog of
        Just (AboutTab about dialog) ->
            about
                == db
                && (case ( purpose, dialog ) of
                        ( PSave _, SaveDialog _ ) ->
                            True

                        ( POpenPull, PullDialog _ ) ->
                            True

                        ( PPullAction, ReviewDialog _ ) ->
                            True

                        ( PPullAction, MergeDialog ) ->
                            True

                        ( PApply (AfterRename _), RenameDialog _ ) ->
                            True

                        ( PApply AfterDelete, DeleteDialog _ ) ->
                            True

                        ( PApply (AfterCreate _), NewDialog _ ) ->
                            True

                        _ ->
                            False
                   )

        _ ->
            False


{-| A request about a tab was answered, but not in a form the app reads. What GitHub was asked
to do is done, so its dialog closes rather than offer to send it again. -}
unreadableInTab : String -> TabPurpose -> String -> Model -> Model
unreadableInTab db purpose why model =
    let
        done =
            { model
                | error = Just ("GitHub did what was asked, but the editor cannot show the result. Look on GitHub before trying again. " ++ why)
                , dialog =
                    if sentByDialog db purpose model then
                        Nothing

                    else
                        model.dialog
            }
    in
    case purpose of
        PSave _ ->
            done

        POpenPull ->
            done

        PPullAction ->
            done

        PListCount ->
            -- unlike a failed count, this says nothing of the page's query
            { model | error = Just why }

        _ ->
            failedInTab db purpose why model


answered : Purpose -> D.Value -> Model -> ( Model, Cmd Msg )
answered purpose value model =
    let
        gitHub =
            model.gitHub

        reading : D.Decoder a -> (a -> ( Model, Cmd Msg )) -> ( Model, Cmd Msg )
        reading decoder f =
            case Answer.read decoder value of
                Ok answer ->
                    f answer

                Err why ->
                    ( failed purpose why model, Cmd.none )
    in
    case purpose of
        PForks ->
            reading Answer.forks (\forks -> ( { model | gitHub = { gitHub | forks = Just forks } }, Cmd.none ))

        PRefs key ->
            reading Answer.refs (\refs -> ( { model | gitHub = { gitHub | refs = Dict.insert key refs gitHub.refs } }, Cmd.none ))

        PPulls ->
            reading Answer.pulls (\pulls -> ( { model | gitHub = { gitHub | pulls = Just (Ok pulls) } }, Cmd.none ))

        PSignIn ->
            reading Answer.user (\user -> signedInAs user model)

        PDeliver done ->
            ( { model | status = Just done }, Cmd.none )

        PSignOut ->
            ( model, Cmd.none )

        PClose ->
            ( model, Cmd.none )

        InTab _ _ ->
            -- answeredInTab's
            ( model, Cmd.none )


{-| Signed in: what asked for it goes on -}
signedInAs : { login : String, name : String } -> Model -> ( Model, Cmd Msg )
signedInAs user model =
    let
        ( dialog, next ) =
            case Maybe.map .body model.dialog of
                Just (SignInDialog d) ->
                    ( Nothing, d.andThen )

                _ ->
                    ( model.dialog, Nothing )
    in
    -- the pull requests' bars learn whether one can merge
    Dict.keys model.tabs
        |> List.foldl (\db -> andThen (refreshPull db)) ( setUser (Just user) { model | dialog = dialog }, Cmd.none )
        |> andThen
            (\m ->
                -- GitHub answers more to someone signed in
                case m.gitHub.pulls of
                    Just (Err _) ->
                        loadPulls m

                    _ ->
                        ( m, Cmd.none )
            )
        |> andThen
            (\m ->
                case next of
                    Just msg ->
                        Dialog.update msg m

                    Nothing ->
                        ( m, Cmd.none )
            )


{-| Who is signed in changed, other than by a request of this tab's -}
userChanged : Maybe { login : String, name : String } -> Model -> ( Model, Cmd Msg )
userChanged user model =
    case user of
        Just u ->
            signedInAs u model

        Nothing ->
            ( setUser Nothing model, Cmd.none )


setUser : Maybe { login : String, name : String } -> Model -> Model
setUser user model =
    let
        gitHub =
            model.gitHub
    in
    { model | gitHub = { gitHub | user = user } }


openedWorkspace : String -> Answer.Opened -> Workspace
openedWorkspace taxonomyRepo opened =
    { saved =
        { origin = Maybe.map2 (\c p -> { commit = c, path = p }) opened.commit opened.path
        , branch = opened.branch
        , pull = opened.pull
        , baseUnreadable = opened.baseUnreadable
        }
    , history = { undo = 0, redo = 0 }
    , problems = problemsByName opened.problems
    , overview = Nothing
    , list = emptyList
    , schema = Nothing
    , changes = emptyChanges taxonomyRepo
    }


{-| The answer to a request about a tab goes to that tab -}
answeredInTab : String -> TabPurpose -> D.Value -> Model -> ( Model, Cmd Msg )
answeredInTab db purpose value model =
    let
        only m =
            ( m, Cmd.none )

        reading : D.Decoder a -> (a -> ( Model, Cmd Msg )) -> ( Model, Cmd Msg )
        reading decoder f =
            case Answer.read decoder value of
                Ok answer ->
                    f answer

                Err why ->
                    only (unreadableInTab db purpose why model)

        -- the rows of a query's answer
        rows : D.Decoder a -> (List a -> Model) -> ( Model, Cmd Msg )
        rows decoder f =
            reading (Answer.rows decoder) (f >> only)
    in
    case purpose of
        POpen ->
            reading Answer.opened
                (\opened ->
                    setTab db (\tab -> { tab | file = Open (openedWorkspace model.gitHub.taxonomyRepo opened) }) model
                        |> load db Nothing
                )

        PListCount ->
            rows (D.field "n" D.int) (\counts -> setList db (\l -> { l | count = List.head counts }) model)

        PListPage ->
            let
                replacing =
                    (workspaceIn db model |> Maybe.map (.list >> .state)) == Just Replacing
            in
            reading (Answer.rows T.listRowDecoder)
                (\page ->
                    ( setList db
                        (\l ->
                            { l
                                | rows =
                                    if replacing then
                                        page

                                    else
                                        l.rows ++ page
                                , state = Ready
                            }
                        )
                        model
                    , if replacing && model.page == OnTab db then
                        Task.attempt (\_ -> Ignored) (Dom.setViewportOf "schema-list" 0 0)

                      else
                        Cmd.none
                    )
                )

        PListRefresh ->
            rows T.listRowDecoder (\found -> setList db (\l -> { l | rows = found, state = Ready }) model)

        PListMembers name ->
            rows T.listRowDecoder (\found -> setList db (\l -> { l | members = Dict.insert name found l.members }) model)

        POverview ->
            rows
                (D.map3 (\n k d -> ( n, k, d ))
                    (D.field "name" D.string)
                    (D.field "kind" D.string)
                    (D.field "deprecated" D.int)
                )
                (\schemas ->
                    setWorkspace db
                        (\ws ->
                            { ws
                                | overview =
                                    Just
                                        { kinds = Dict.fromList (List.map (\( n, k, _ ) -> ( n, k )) schemas)
                                        , deprecated = List.length (List.filter (\( _, _, d ) -> d /= 0) schemas)
                                        }
                            }
                        )
                        model
                )

        PHeader ->
            rows T.headerDecoder
                (\headers -> setSchema db (\s -> { s | header = List.head headers |> Maybe.map Found |> Maybe.withDefault NoSuchSchema }) model)

        PReferences ->
            rows T.referenceDecoder (\found -> setSchema db (\s -> { s | references = found }) model)

        PPrimitives ->
            rows T.primitiveDecoder (\found -> setSchema db (\s -> { s | primitives = found }) model)

        PEnumConsts ->
            rows T.enumConstDecoder (\found -> setSchema db (\s -> { s | enumConsts = found }) model)

        PUsers name ->
            rows T.userDecoder
                (\users ->
                    setSchema db
                        (\s ->
                            let
                                usedBy =
                                    s.usedBy
                            in
                            { s | usedBy = { usedBy | users = Dict.insert name users usedBy.users } }
                        )
                        model
                )

        PExample ->
            reading Answer.example
                (\answer ->
                    only
                        (setSchema db
                            (\s ->
                                let
                                    example =
                                        s.example
                                in
                                { s | example = { example | value = Just answer.value, collapsed = answer.collapsed } }
                            )
                            model
                        )
                )

        PDefinition ->
            reading Answer.definition
                (\lines ->
                    only
                        (setSchema db
                            (\s ->
                                let
                                    definition =
                                        s.definition
                                in
                                { s | definition = { definition | lines = lines, unfolded = Set.empty } }
                            )
                            model
                        )
                )

        PApply after ->
            applied db after value model

        PChanges ->
            let
                filtersChanged =
                    Dict.get db model.tabs
                        |> Maybe.map (.params >> .q >> Search.parse >> List.member Search.Changed)
                        |> Maybe.withDefault False
            in
            reading Answer.ownChanges
                (\{ own, changed, unsaved } ->
                    setChanges db
                        (\c ->
                            { c
                                | own = Just own
                                , changed = changed
                                , unsaved = unsaved
                                , error = Nothing

                                -- its indexes are into the list it was asked on
                                , confirmRevert =
                                    if Maybe.map (sameEdits own) c.own == Just True then
                                        c.confirmRevert

                                    else
                                        Nothing
                            }
                        )
                        model
                        |> (if filtersChanged then
                                refreshList db

                            else
                                only
                           )
                )

        PCompare other ->
            reading Answer.changes
                (\changes ->
                    let
                        same c =
                            c.with == other && sameEdits changes c.changes
                    in
                    only
                        (setChanges db
                            (\c ->
                                { c
                                    | compared = Just { with = other, changes = changes }
                                    , compareError = Nothing

                                    -- what is unticked keeps only while the list stays the same
                                    , unticked =
                                        if Maybe.map same c.compared == Just True then
                                            c.unticked

                                        else
                                            []
                                }
                            )
                            model
                        )
                )

        PSuggest for ->
            reading (suggestionsDecoder for) (\found -> only (suggestionsArrived db for False found model))

        PSuggestMore for ->
            reading (suggestionsDecoder for) (\found -> only (suggestionsArrived db for True found model))

        PDialogUsers ->
            reading (Answer.rows T.userDecoder)
                (\users ->
                    only
                        (changeDialog
                            (\dialog ->
                                case dialog of
                                    RenameDialog d ->
                                        RenameDialog { d | users = Just users }

                                    DeleteDialog d ->
                                        DeleteDialog { d | users = Just users }

                                    _ ->
                                        dialog
                            )
                            model
                        )
                )

        PSave { onto } ->
            case Dict.get db model.tabs |> Maybe.map .source of
                Just from ->
                    reading Answer.saved (\saved -> savedTo db from onto saved value model)

                Nothing ->
                    only model

        POpenPull ->
            reading pullInfoDecoder
                (\pr ->
                    let
                        moved =
                            nowPull db purpose pr model
                    in
                    case String.split "/" pr.repo of
                        [ owner, repo ] ->
                            moveWorkspace db (Pull { owner = owner, repo = repo, number = pr.number }) moved

                        _ ->
                            only moved
                )

        PPull ->
            reading pullInfoDecoder (\pr -> only (setSaved db (\s -> { s | pull = Just pr }) model))

        PPullAction ->
            reading pullInfoDecoder (\pr -> only (nowPull db purpose pr model))

        PRename ->
            -- only now does the bridge know the new name; a save may have brought in what the
            -- default branch had, so everything on screen is asked for again
            refresh db model |> andThen (requestChanges db)


{-| What was asked about a tab's pull request is done, which its dialog closes on. What was asked
of it before that is out of date. -}
nowPull : String -> TabPurpose -> PullInfo -> Model -> Model
nowPull db purpose pr model =
    (if sentByDialog db purpose model then
        closeDialogOf db model

     else
        model
    )
        |> forget db ((==) PPull)
        |> setSaved db (\s -> { s | pull = Just pr })


{-| A tab was saved. It is now the branch it was saved on; a pull request's stays its pull
request when the commit went onto its branch. -}
savedTo : String -> Source -> Bool -> Answer.Saved -> D.Value -> Model -> ( Model, Cmd Msg )
savedTo db from onto saved value model =
    let
        source =
            case ( from, onto, String.split "/" saved.repo ) of
                ( Pull _, True, _ ) ->
                    from

                ( _, _, [ owner, repo ] ) ->
                    GitHub { owner = owner, repo = repo, ref = saved.branch }

                _ ->
                    from

        said =
            case ( sentByDialog db (PSave { onto = onto }) model, Maybe.map .body model.dialog ) of
                ( True, Just (AboutTab _ (SaveDialog d)) ) ->
                    showDialog
                        (AboutTab db
                            (SavedDialog { repo = saved.repo, branch = saved.branch, url = saved.url, message = d.message, theirs = saved.theirs })
                        )
                        model

                _ ->
                    -- its dialog was closed while it ran
                    { model | status = Just ("Saved to " ++ saved.branch ++ " in " ++ saved.repo ++ ".") }
    in
    said
        |> (if onto then
                identity

            else
                -- it is no longer the pull request that was asked about
                forget db ((==) PPull)
           )
        |> recheck db value
        |> setChanges db (\c -> { c | unsaved = 0 })
        |> setSaved db
            (\s ->
                { s
                    | origin = Just { commit = saved.sha, path = "Master-OB-OpenAPI.yaml" }
                    , branch = Just { repo = saved.repo, branch = saved.branch }
                    , pull =
                        if onto then
                            s.pull

                        else
                            Nothing
                    , baseUnreadable = s.baseUnreadable && onto
                }
            )
        |> moveWorkspace db source


problemsByName : List T.Problem -> Dict String (List T.Problem)
problemsByName problems =
    List.foldr (\p -> Dict.update p.name (\v -> Just (p :: Maybe.withDefault [] v))) Dict.empty problems


changeLogMarkdown : List String -> String
changeLogMarkdown log =
    String.join "\n" (List.map (\sentence -> "- " ++ sentence) log)


searchLabel : String -> String
searchLabel q =
    if q == "" then
        "All schemas"

    else
        q
