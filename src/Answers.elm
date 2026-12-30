module Answers exposing (changeLogMarkdown, respond, searchLabel, setUser)

{-| What each answer from the bridge does.
-}

import Browser.Dom as Dom
import Dialogs exposing (closeDialogOf, dialogDb, editDialog, setProgress)
import Dict exposing (Dict)
import Json.Decode as D
import Json.Encode as E
import Model exposing (..)
import Requests exposing (andThen, load, moveWorkspace, refresh, refreshList, refreshPull, requestChanges, requestCompare, rowsOf, setParamsOf, settle)
import Route exposing (SchemaTab(..), Source(..))
import Search
import Set
import Suggest exposing (suggestionsArrived)
import Task
import Taxonomy as T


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
            if Maybe.andThen dialogDb model.dialog == Just db then
                { model
                    | dialog =
                        Maybe.map
                            (\dialog ->
                                case dialog of
                                    RenameDialog d ->
                                        RenameDialog { d | error = Just err }

                                    DeleteDialog d ->
                                        DeleteDialog { d | error = Just err }

                                    NewDialog d ->
                                        NewDialog { d | error = Just err }

                                    _ ->
                                        dialog
                            )
                            model.dialog
                }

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
            setWorkspace db (recheck value) model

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

        go push change =
            refreshList db (closeDialogOf db updated) |> andThen (setParamsOf db push change)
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


{-| The workspace's problems and history, as an answer that changed it says they are now -}
recheck : D.Value -> Workspace -> Workspace
recheck value ws =
    { ws
        | problems = D.decodeValue (D.field "problems" (D.list T.problemDecoder)) value |> Result.withDefault [] |> problemsByName
        , history =
            D.decodeValue (D.field "history" (D.map2 (\u r -> { undo = u, redo = r }) (D.field "undo" D.int) (D.field "redo" D.int))) value
                |> Result.withDefault { undo = 0, redo = 0 }
    }


changesDecoder : D.Decoder Changes
changesDecoder =
    D.map4 Changes
        (D.field "edits" (D.list D.value))
        (D.field "needs" (D.list (D.list D.int)))
        (D.field "neededBy" (D.list (D.list D.int)))
        (D.field "log" (D.list D.string))


{-| Acts on the bridge's answer to a request. Signing in goes on to what asked for it, so this
takes the app's update to run that with -}
respond : (Msg -> Model -> ( Model, Cmd Msg )) -> Purpose -> String -> D.Value -> Model -> ( Model, Cmd Msg )
respond resume purpose tag value model =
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
                answered resume purpose value model


failed : Purpose -> String -> Model -> Model
failed purpose err model =
    let
        gitHub =
            model.gitHub
    in
    case purpose of
        PForks ->
            -- suggestions are a help: without them the fields still take any text
            { model | gitHub = { gitHub | forks = Just [] } }

        PRefs key ->
            { model | gitHub = { gitHub | refs = Dict.insert key { branches = [], tags = [] } gitHub.refs } }

        PPulls ->
            { model | gitHub = { gitHub | pulls = Just (Err err) } }

        PSignIn ->
            case model.dialog of
                Just (SignInDialog _) ->
                    { model | dialog = Maybe.map (setProgress (Refused err)) model.dialog }

                _ ->
                    { model | error = Just err }

        _ ->
            { model | status = Nothing, error = Just err }


{-| A request about a tab failed: the reason shows where what was asked for would -}
failedInTab : String -> TabPurpose -> String -> Model -> Model
failedInTab db purpose err model =
    let
        -- in the dialog that sent it, if it is still open
        inDialog isIt why =
            case model.dialog of
                Just dialog ->
                    if dialogDb dialog == Just db && isIt dialog then
                        { model | dialog = Just (setProgress (Refused err) dialog) }

                    else
                        { model | error = Just why }

                Nothing ->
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
            inDialog
                (\d ->
                    case d of
                        SaveDialog _ ->
                            True

                        _ ->
                            False
                )
                ("Could not save to GitHub: " ++ err)

        POpenPull ->
            inDialog
                (\d ->
                    case d of
                        PullDialog _ ->
                            True

                        _ ->
                            False
                )
                ("Could not open the pull request: " ++ err)

        PPullAction ->
            inDialog
                (\d ->
                    case d of
                        ReviewDialog _ ->
                            True

                        MergeDialog _ ->
                            True

                        _ ->
                            False
                )
                err

        _ ->
            { model | status = Nothing, error = Just err }


answered : (Msg -> Model -> ( Model, Cmd Msg )) -> Purpose -> D.Value -> Model -> ( Model, Cmd Msg )
answered resume purpose value model =
    let
        gitHub =
            model.gitHub
    in
    case purpose of
        PForks ->
            ( { model
                | gitHub =
                    { gitHub
                        | forks =
                            D.decodeValue
                                (D.field "forks"
                                    (D.list
                                        (D.map3 Fork (D.field "owner" D.string) (D.field "repo" D.string) (D.field "defaultBranch" D.string))
                                    )
                                )
                                value
                                |> Result.withDefault []
                                |> Just
                    }
              }
            , Cmd.none
            )

        PRefs key ->
            ( { model
                | gitHub =
                    { gitHub
                        | refs =
                            Dict.insert key
                                (D.decodeValue
                                    (D.map2 (\b t -> { branches = b, tags = t })
                                        (D.field "branches" (D.list D.string))
                                        (D.field "tags" (D.list D.string))
                                    )
                                    value
                                    |> Result.withDefault { branches = [], tags = [] }
                                )
                                gitHub.refs
                    }
              }
            , Cmd.none
            )

        PPulls ->
            ( { model
                | gitHub =
                    { gitHub
                        | pulls =
                            Just
                                (D.decodeValue
                                    (D.field "pulls"
                                        (D.list
                                            (D.map5 PullSummary
                                                (D.field "number" D.int)
                                                (D.field "title" D.string)
                                                (D.field "author" D.string)
                                                (D.field "head" D.string)
                                                (D.field "draft" D.bool)
                                            )
                                        )
                                    )
                                    value
                                    |> Result.mapError D.errorToString
                                )
                    }
              }
            , Cmd.none
            )

        PSignIn ->
            let
                user =
                    D.decodeValue (D.map2 (\l n -> { login = l, name = n }) (D.field "login" D.string) (D.field "name" D.string)) value
                        |> Result.toMaybe

                ( dialog, next ) =
                    case model.dialog of
                        Just (SignInDialog d) ->
                            ( Nothing, d.andThen )

                        other ->
                            ( other, Nothing )
            in
            -- the pull requests' bars learn whether one can merge
            Dict.keys model.tabs
                |> List.foldl (\db -> andThen (refreshPull db)) ( setUser user { model | dialog = dialog }, Cmd.none )
                |> andThen
                    (\m ->
                        case next of
                            Just msg ->
                                resume msg m

                            Nothing ->
                                ( m, Cmd.none )
                    )

        PDeliver done ->
            ( { model | status = Just done }, Cmd.none )

        PSignOut ->
            ( model, Cmd.none )

        PClose ->
            ( model, Cmd.none )

        InTab _ _ ->
            -- answeredInTab's
            ( model, Cmd.none )


setUser : Maybe { login : String, name : String } -> Model -> Model
setUser user model =
    let
        gitHub =
            model.gitHub
    in
    { model | gitHub = { gitHub | user = user } }


openedWorkspace : String -> D.Value -> Workspace
openedWorkspace taxonomyRepo value =
    let
        field name decoder =
            D.decodeValue (D.field name decoder) value |> Result.toMaybe
    in
    { saved =
        { origin = Maybe.map2 (\c p -> { commit = c, path = p }) (field "commit" D.string) (field "path" D.string)
        , branch = field "branch" (D.map2 (\r b -> { repo = r, branch = b }) (D.field "repo" D.string) (D.field "branch" D.string))
        , pull = field "pull" pullInfoDecoder
        , baseUnreadable = field "baseUnreadable" D.bool |> Maybe.withDefault False
        }
    , history = { undo = 0, redo = 0 }
    , problems = field "problems" (D.list T.problemDecoder) |> Maybe.withDefault [] |> problemsByName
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
    in
    case purpose of
        POpen ->
            setTab db (\tab -> { tab | file = Open (openedWorkspace model.gitHub.taxonomyRepo value) }) model
                |> load db Nothing

        PListCount ->
            only (setList db (\l -> { l | count = rowsOf (D.field "n" D.int) value |> List.head }) model)

        PListPage ->
            let
                page =
                    rowsOf T.listRowDecoder value

                replacing =
                    (workspaceIn db model |> Maybe.map (.list >> .state)) == Just Replacing
            in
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

        PListRefresh ->
            only (setList db (\l -> { l | rows = rowsOf T.listRowDecoder value, state = Ready }) model)

        PListMembers name ->
            only (setList db (\l -> { l | members = Dict.insert name (rowsOf T.listRowDecoder value) l.members }) model)

        POverview ->
            let
                rows =
                    rowsOf
                        (D.map3 (\n k d -> ( n, k, d ))
                            (D.field "name" D.string)
                            (D.field "kind" D.string)
                            (D.field "deprecated" (D.oneOf [ D.int, D.map (\b -> if b then 1 else 0) D.bool ]))
                        )
                        value
            in
            only
                (setWorkspace db
                    (\ws ->
                        { ws
                            | overview =
                                Just
                                    { kinds = Dict.fromList (List.map (\( n, k, _ ) -> ( n, k )) rows)
                                    , deprecated = List.length (List.filter (\( _, _, d ) -> d /= 0) rows)
                                    }
                        }
                    )
                    model
                )

        PHeader ->
            only
                (setSchema db
                    (\s -> { s | header = rowsOf T.headerDecoder value |> List.head |> Maybe.map Found |> Maybe.withDefault NoSuchSchema })
                    model
                )

        PReferences ->
            only (setSchema db (\s -> { s | references = rowsOf T.referenceDecoder value }) model)

        PPrimitives ->
            only (setSchema db (\s -> { s | primitives = rowsOf T.primitiveDecoder value }) model)

        PEnumConsts ->
            only (setSchema db (\s -> { s | enumConsts = rowsOf T.enumConstDecoder value }) model)

        PUsers name ->
            only
                (setSchema db
                    (\s ->
                        let
                            usedBy =
                                s.usedBy
                        in
                        { s | usedBy = { usedBy | users = Dict.insert name (rowsOf T.userDecoder value) usedBy.users } }
                    )
                    model
                )

        PExample ->
            let
                path =
                    D.list (D.oneOf [ D.string, D.map String.fromInt D.int ])

                collapsed =
                    D.decodeValue (D.field "collapsed" (D.list (D.map2 Tuple.pair (D.field "path" path) (D.field "schema" D.string)))) value
                        |> Result.withDefault []
            in
            only
                (setSchema db
                    (\s ->
                        let
                            example =
                                s.example
                        in
                        { s
                            | example =
                                { example
                                    | value = D.decodeValue (D.field "value" T.jsonDecoder) value |> Result.toMaybe
                                    , collapsed = Dict.fromList collapsed
                                }
                        }
                    )
                    model
                )

        PDefinition ->
            let
                lineLink =
                    D.oneOf
                        [ D.map DrillIn (D.field "in" D.string)
                        , D.map GoTo (D.field "ref" D.string)
                        ]

                codeAndComment =
                    D.map3 DefinitionLine (D.index 0 D.string) (D.index 1 D.string) (D.index 2 (D.nullable lineLink))
            in
            only
                (setSchema db
                    (\s ->
                        let
                            definition =
                                s.definition
                        in
                        { s
                            | definition =
                                { definition
                                    | lines = D.decodeValue (D.field "lines" (D.list codeAndComment)) value |> Result.withDefault []
                                    , unfolded = Set.empty
                                }
                        }
                    )
                    model
                )

        PApply after ->
            applied db after value model

        PChanges ->
            let
                own =
                    D.decodeValue changesDecoder value |> Result.withDefault { edits = [], needs = [], neededBy = [], log = [] }

                filtersChanged =
                    Dict.get db model.tabs
                        |> Maybe.map (.params >> .q >> Search.parse >> List.member Search.Changed)
                        |> Maybe.withDefault False
            in
            setChanges db
                (\c ->
                    { c
                        | own = Just own
                        , changed = D.decodeValue (D.field "changed" (D.list D.string)) value |> Result.withDefault []
                        , unsaved = D.decodeValue (D.field "unsaved" D.int) value |> Result.withDefault (List.length own.edits)
                        , error = Nothing
                    }
                )
                model
                |> (if filtersChanged then
                        refreshList db

                    else
                        only
                   )

        PCompare other ->
            let
                changes =
                    D.decodeValue changesDecoder value |> Result.withDefault { edits = [], needs = [], neededBy = [], log = [] }

                same c =
                    c.with == other && List.map (E.encode 0) c.changes.edits == List.map (E.encode 0) changes.edits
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

        PSuggest for ->
            only (suggestionsArrived db for False value model)

        PSuggestMore for ->
            only (suggestionsArrived db for True value model)

        PDialogUsers ->
            let
                users =
                    Just (rowsOf T.userDecoder value)
            in
            editDialog
                (\dialog ->
                    case dialog of
                        RenameDialog d ->
                            RenameDialog { d | users = users }

                        DeleteDialog d ->
                            DeleteDialog { d | users = users }

                        _ ->
                            dialog
                )
                model

        PSave { onto } ->
            case
                ( D.decodeValue
                    (D.map5 (\r b sha u theirs -> { repo = r, branch = b, sha = sha, url = u, theirs = theirs })
                        (D.field "repo" D.string)
                        (D.field "branch" D.string)
                        (D.field "sha" D.string)
                        (D.field "url" D.string)
                        (D.field "theirs" D.int)
                    )
                    value
                , Dict.get db model.tabs
                )
            of
                ( Ok saved, Just tab ) ->
                    let
                        -- the workspace is now the branch it was saved on; a pull request's
                        -- stays its pull request when the commit went onto its branch
                        source =
                            case ( tab.source, onto, String.split "/" saved.repo ) of
                                ( Pull _, True, _ ) ->
                                    tab.source

                                ( _, _, [ owner, repo ] ) ->
                                    GitHub { owner = owner, repo = repo, ref = saved.branch }

                                _ ->
                                    tab.source

                        said =
                            case model.dialog of
                                Just (SaveDialog d) ->
                                    if d.db == db then
                                        { model | dialog = Just (SavedDialog { db = db, repo = saved.repo, branch = saved.branch, url = saved.url, message = d.message, theirs = saved.theirs }) }

                                    else
                                        model

                                _ ->
                                    -- its dialog was closed while it ran
                                    { model | status = Just ("Saved to " ++ saved.branch ++ " in " ++ saved.repo ++ ".") }
                    in
                    said
                        |> setWorkspace db (recheck value)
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

                _ ->
                    only model

        POpenPull ->
            case D.decodeValue pullInfoDecoder value of
                Ok pr ->
                    let
                        moved =
                            closeDialogOf db model |> setSaved db (\s -> { s | pull = Just pr })
                    in
                    case String.split "/" pr.repo of
                        [ owner, repo ] ->
                            moveWorkspace db (Pull { owner = owner, repo = repo, number = pr.number }) moved

                        _ ->
                            only moved

                Err _ ->
                    only model

        PPull ->
            case D.decodeValue pullInfoDecoder value of
                Ok pr ->
                    only (setSaved db (\s -> { s | pull = Just pr }) model)

                Err _ ->
                    only model

        PPullAction ->
            case D.decodeValue pullInfoDecoder value of
                Ok pr ->
                    only (closeDialogOf db model |> setSaved db (\s -> { s | pull = Just pr }))

                Err _ ->
                    only model

        PRename ->
            -- only now does the bridge know the new name; a save may have brought in what the
            -- default branch had, so everything on screen is asked for again
            refresh db model |> andThen (requestChanges db)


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
