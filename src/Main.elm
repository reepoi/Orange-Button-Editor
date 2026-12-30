module Main exposing (main)

{-| The editor: workspaces, each with a list of schemas on the left and the selected
schema on the right (design doc, Workspace UI). The Edit toggle turns the detail
view's fields into inputs in the same layout (design doc, Workspace UI, Editing).
-}

import Browser
import Browser.Dom as Dom
import Browser.Navigation as Nav
import Dict exposing (Dict)
import Edit exposing (Edit, Relation(..))
import Element exposing (..)
import Element.Background as Background
import Element.Border as Border
import Element.Events as Events
import Element.Font as Font
import Element.Input as Input
import File exposing (File)
import File.Select
import Html
import Html.Attributes
import Html.Events
import Json.Decode as D
import Json.Encode as E
import Ports
import Random
import Route exposing (Params, Route(..), Source(..), Tab(..))
import Search
import Set exposing (Set)
import Svg
import Svg.Attributes as SA
import Task
import Taxonomy as T
import Time
import Url exposing (Url)


main : Program D.Value Model Msg
main =
    Browser.application
        { init = init
        , view = view
        , update = update
        , subscriptions = \_ -> Ports.fromBridge FromBridge
        , onUrlRequest = UrlRequested
        , onUrlChange = UrlChanged
        }



-- MODEL


type alias Workspace =
    { source : Source
    , title : String
    , problems : Dict String (List T.Problem)
    , undo : Int
    , redo : Int
    , changed : List String
    , changeCount : Int
    , unsaved : Int
    , origin : Maybe { commit : String, path : String }
    , branch : Maybe { repo : String, branch : String }
    , pull : Maybe PullInfo
    , baseUnreadable : Bool
    }


{-| A tab whose file is not open yet: still loading, or with why it could not be opened.
Each tab loads its own file, so one never waits for another. -}
type alias Opening =
    { source : Source
    , title : String
    , error : Maybe String
    }


{-| A pull request, as its bar shows it (design doc, GitHub integration, Pull requests).
mergeable is Nothing while GitHub is still working it out. canMerge is whether the person
signed in can push to the repository, which merging needs. -}
type alias PullInfo =
    { repo : String
    , number : Int
    , title : String
    , url : String
    , author : String
    , state : String
    , mergeable : Maybe Bool
    , mergeableState : String
    , canMerge : Bool
    , baseRef : String
    , headRepo : String
    , headRef : String
    , headSha : String
    }


pullInfoDecoder : D.Decoder PullInfo
pullInfoDecoder =
    D.succeed PullInfo
        |> andMap (D.field "repo" D.string)
        |> andMap (D.field "number" D.int)
        |> andMap (D.field "title" D.string)
        |> andMap (D.field "url" D.string)
        |> andMap (D.field "author" D.string)
        |> andMap (D.field "state" D.string)
        |> andMap (D.field "mergeable" (D.nullable D.bool))
        |> andMap (D.field "mergeableState" D.string)
        |> andMap (D.field "canMerge" D.bool)
        |> andMap (D.field "baseRef" D.string)
        |> andMap (D.field "headRepo" D.string)
        |> andMap (D.field "headRef" D.string)
        |> andMap (D.field "headSha" D.string)


andMap : D.Decoder a -> D.Decoder (a -> b) -> D.Decoder b
andMap =
    D.map2 (|>)


{-| An open pull request of the taxonomy repository, as the start screen lists it -}
type alias PullSummary =
    { number : Int, title : String, author : String, head : String, draft : Bool }


{-| A workspace's changes since it was opened (design doc, Diff): the edits, the indexes of
the edits each depends on, and the change log -}
type alias Changes =
    { edits : List D.Value
    , dependencies : List (List Int)
    , log : List String
    }


{-| What a workspace is compared with (design doc, Diff): the edits that would make it match
the other taxonomy, listed for the workspace named db -}
type alias Compared =
    { db : String, with : Source, changes : Changes }


{-| The choices of the Changes view's Compare with -}
type CompareChoice
    = CompareSource
    | CompareWith Source
    | CompareOther


{-| What a pending request is for. A response whose request is no longer pending (the user
moved on) is dropped, so a late answer never overwrites the current view.
-}
type Purpose
    = POpen String
    | PListCount
    | PListPage
    | PListRefresh
    | PListMembers String String
    | PSummary
    | PHeader
    | PReferences
    | PPrimitives
    | PEnumConsts
    | PUsers String
    | PExample
    | PDefinition
    | PDeliver String
    | PApply After
    | PChanges
    | PCompare String Source
    | PSuggest SuggestFor
    | PSuggestMore SuggestFor
    | PDialogUsers
    | PClose
    | PSignIn
    | PSignOut
    | PSave
    | PForks
    | PRefs String
    | PRename
    | POpenPull
    | PPull String
    | PPullAction
    | PPulls


{-| What the overview counts, for the workspace db: each schema's kind by name, so the
warnings can be told by kind too, and how many are deprecated -}
type alias Summary =
    { db : String
    , kinds : Dict String String
    , deprecated : Int
    }


summarySql : String
summarySql =
    "SELECT name, kind, deprecated FROM schema"


{-| What to do once an edit is applied, or where to show why it was not -}
type After
    = AfterDraft String
    | AfterNewEnumConst String
    | AfterRename String
    | AfterDelete
    | AfterCreate String
    | AfterPicker
    | AfterPlain
    | AfterConstraint
    | AfterRevert
    | AfterBringIn


type SuggestFor
    = ForPicker
    | ForNew
    | ForSearch String


{-| A field being edited. Its text is kept until the edit is applied; a rejected edit keeps
it, with the error, until the user fixes or reverts it. -}
type alias Draft =
    { text : String
    , error : Maybe String
    }


type Field
    = FDescription
    | FUsageTips
    | FEnumConstTitle String String
    | FEnumConstDescription String String
    | FNewConst String
    | FNewTitle String
    | FNewDescription String
    | FPattern String


fieldKey : Field -> String
fieldKey field =
    case field of
        FDescription ->
            "description"

        FUsageTips ->
            "usage_tips"

        FEnumConstTitle f c ->
            "enum-const-title " ++ f ++ " " ++ c

        FEnumConstDescription f c ->
            "enum-const-description " ++ f ++ " " ++ c

        FNewConst f ->
            "new-const " ++ f

        FNewTitle f ->
            "new-title " ++ f

        FNewDescription f ->
            "new-description " ++ f

        FPattern prop ->
            "pattern " ++ prop


{-| Choosing a schema to refer to: only kinds allowed_reference permits are offered -}
type alias Picker =
    { relation : Relation
    , text : String
    , suggestions : List ( String, String )
    , next : Maybe SuggestCursor
    , error : Maybe String
    }


{-| Where the next page of suggestions starts: the (later, name) the last one ended with.
Nothing when there are no more, or while the next page loads. -}
type alias SuggestCursor =
    ( Int, String )


{-| Adding a constraint to one of an item type's own enumeration constants -}
type alias ConstraintForm =
    { field : String
    , const : String
    , prop : String
    , format : Maybe String
    , pattern : String
    , error : Maybe String
    }


type Dialog
    = RenameDialog { name : String, text : String, users : Maybe (List T.User), error : Maybe String }
    | DeleteDialog { name : String, users : Maybe (List T.User), error : Maybe String }
    | CloseWorkspaceDialog { db : String, title : String, changes : Int }
    | SignInDialog { token : String, error : Maybe String, checking : Bool, andThen : Maybe Msg }
    | SaveDialog SaveForm
    | PullDialog { title : String, opening : Bool, error : Maybe String }
    | ReviewDialog { event : String, body : String, sending : Bool, error : Maybe String }
    | MergeDialog { sending : Bool, error : Maybe String }
    | NewDialog NewSchema


{-| Saving a workspace to GitHub: a commit on the branch it is on (onto), or on a new branch
(design doc, GitHub integration, Saving). No pull request is opened; that is a step of its
own. -}
type alias SaveForm =
    { onto : Bool
    , branch : String
    , message : String
    , saving : Bool
    , error : Maybe String
    , saved : Maybe { repo : String, branch : String, url : String }
    }


{-| A GitHub source as the start screen and Compare with take it: owner, repository and ref,
each with a dropdown of suggestions while it has the focus. typed is False until the person
types, so a field shows every suggestion when it is entered, not only the one it holds.
compare is whether it is Compare with's, which compares rather than opens. -}
type alias SourceForm =
    { owner : String
    , repo : String
    , ref : String
    , open : Maybe SourceField
    , typed : Bool
    , index : Int
    , compare : Bool
    }


type SourceField
    = OwnerField
    | RepoField
    | RefField


{-| A fork of the taxonomy repository, from GitHub's list of its forks -}
type alias Fork =
    { owner : String, repo : String, defaultBranch : String }


type alias NewSchema =
    { kind : String
    , name : String
    , children : List String
    , query : String
    , suggestions : List ( String, String )
    , next : Maybe SuggestCursor
    , itemsAre : Relation

    -- an item type's first primitive, which it needs unless it composes another
    , primitive : Maybe String
    , error : Maybe String
    }


type alias Crumb =
    { label : String
    , q : String
    , selected : Maybe String
    }


type alias ListState =
    { rows : List T.ListRow
    , count : Maybe Int
    , loading : Bool
    , compiled : Search.Compiled
    , error : Maybe String
    , replacing : Bool
    }


{-| The list's open objects and arrays, by path from a row of the list, and the members of
those of the workspace db that have loaded. Edits reload the members of the open ones. -}
type alias ListTree =
    { db : String
    , members : Dict String (List T.ListRow)
    , open : Set (List String)
    }


type alias Detail =
    { header : Maybe T.Header
    , missing : Bool
    , references : List T.Reference
    , primitives : List T.Primitive
    , enumConsts : List T.EnumConst
    }


type alias UsedByState =
    { root : Maybe String
    , users : Dict String (List T.User)
    , open : Set String
    }


type alias ExampleState =
    { for : Maybe ( String, Int, Int )
    , depth : Int
    , opened : List (List String)
    , value : Maybe T.Json
    , collapsed : Dict (List String) String
    , error : Maybe String
    }


{-| The OpenAPI tab: the selected schema as the file writes it, with the elements it refers
to resolved in place, as lines of code and comment
-}
type alias DefinitionState =
    { for : Maybe String
    , lines : List DefinitionLine
    , error : Maybe String

    -- the long descriptions opened, by line: the others are folded to one line
    , unfolded : Set Int
    }


type alias DefinitionLine =
    { code : String, comment : String, link : Maybe LineLink }


{-| A member's key drills into it as a member of its object; a $ref goes to its schema
-}
type LineLink
    = DrillIn String
    | GoTo String


type alias Model =
    { key : Nav.Key
    , route : Route
    , workspaces : Dict String Workspace

    -- the tabs still loading or that failed to, by database: never one that is in workspaces
    , opening : Dict String Opening
    , nextId : Int
    , pending : Dict Int Purpose

    -- drafts whose edit went in, by key and text: they stay on screen until the schema has
    -- reloaded with them, so the old value never shows in between
    , settling : List ( String, String )
    , nextLocal : Int
    , status : Maybe String
    , error : Maybe String
    , searchBox : Search.Box
    , completions : List ( String, String )
    , completionIndex : Int
    , trail : List Crumb
    , list : ListState
    , listTree : ListTree
    , detail : Detail
    , summary : Maybe Summary
    , usedBy : UsedByState
    , example : ExampleState
    , definition : DefinitionState
    , editing : Bool
    , drafts : Dict String Draft
    , picker : Maybe Picker
    , dialog : Maybe Dialog
    , changes : Maybe Changes
    , changesError : Maybe String
    , confirmRevert : Maybe (List Int)
    , showEdits : Bool
    , compared : Maybe Compared
    , compareError : Maybe String
    , unticked : List Int
    , compareOther : Bool
    , compareForm : SourceForm
    , constraintForm : Maybe ConstraintForm
    , enumerationChosen : Dict String Bool -- per primitive of the open item type, whether enumeration or another format was chosen while it has no constant
    , exportMenu : Bool
    , taxonomyRepo : String
    , gitHub : Maybe { login : String, name : String }
    , sourceForm : SourceForm
    , forks : Maybe (List Fork)
    , refs : Dict String { branches : List String, tags : List String }
    , pulls : Maybe (Result String (List PullSummary))
    }


emptyList : ListState
emptyList =
    { rows = [], count = Nothing, loading = False, compiled = { where_ = "1", params = [] }, error = Nothing, replacing = False }


emptyDetail : Detail
emptyDetail =
    { header = Nothing, missing = False, references = [], primitives = [], enumConsts = [] }


emptyUsedBy : UsedByState
emptyUsedBy =
    { root = Nothing, users = Dict.empty, open = Set.empty }


emptyExample : ExampleState
emptyExample =
    { for = Nothing, depth = 2, opened = [], value = Nothing, collapsed = Dict.empty, error = Nothing }


emptyDefinition : DefinitionState
emptyDefinition =
    { for = Nothing, lines = [], error = Nothing, unfolded = Set.empty }


defaultParams : Params
defaultParams =
    { q = "", selected = Nothing, tab = Details, seed = 1, changes = False, compare = Nothing }


taxonomyRepoOf : D.Value -> String
taxonomyRepoOf flags =
    D.decodeValue (D.field "taxonomyRepo" D.string) flags |> Result.withDefault "reepoi/Orange-Button-Taxonomy"


init : D.Value -> Url -> Nav.Key -> ( Model, Cmd Msg )
init flags url key =
    sync Nothing
        { key = key
        , route = Route.fromUrl url
        , workspaces = Dict.empty
        , opening = Dict.empty
        , nextId = 1
        , pending = Dict.empty
        , settling = []
        , nextLocal = 1
        , status = Nothing
        , error = Nothing
        , searchBox = { pills = [], input = "" }
        , completions = []
        , completionIndex = 0
        , trail = []
        , list = emptyList
        , listTree = { db = "", members = Dict.empty, open = Set.empty }
        , detail = emptyDetail
        , summary = Nothing
        , usedBy = emptyUsedBy
        , example = emptyExample
        , definition = emptyDefinition
        , editing = False
        , drafts = Dict.empty
        , picker = Nothing
        , dialog = Nothing
        , changes = Nothing
        , changesError = Nothing
        , confirmRevert = Nothing
        , showEdits = False
        , compared = Nothing
        , compareError = Nothing
        , unticked = []
        , compareOther = False
        , compareForm =
            case String.split "/" (taxonomyRepoOf flags) of
                [ owner, repo ] ->
                    { owner = owner, repo = repo, ref = "", open = Nothing, typed = False, index = 0, compare = True }

                _ ->
                    { owner = "", repo = "", ref = "", open = Nothing, typed = False, index = 0, compare = True }
        , constraintForm = Nothing
        , enumerationChosen = Dict.empty
        , exportMenu = False
        , taxonomyRepo = taxonomyRepoOf flags
        , gitHub =
            -- kept by the bridge across a reload
            D.decodeValue (D.field "gitHub" (D.map2 (\l n -> { login = l, name = n }) (D.field "login" D.string) (D.field "name" D.string))) flags
                |> Result.toMaybe
        , sourceForm =
            case String.split "/" (taxonomyRepoOf flags) of
                [ owner, repo ] ->
                    { owner = owner, repo = repo, ref = "main", open = Nothing, typed = False, index = 0, compare = False }

                _ ->
                    { owner = "", repo = "", ref = "main", open = Nothing, typed = False, index = 0, compare = False }
        , forks = Nothing
        , refs = Dict.empty
        , pulls = Nothing
        }



-- REQUESTS


send : Purpose -> List ( String, E.Value ) -> Model -> ( Model, Cmd Msg )
send purpose fields model =
    ( { model | nextId = model.nextId + 1, pending = Dict.insert model.nextId purpose model.pending }
    , Ports.toBridge (E.object (( "id", E.int model.nextId ) :: fields))
    )


query : Purpose -> String -> String -> List E.Value -> Model -> ( Model, Cmd Msg )
query purpose db sql params =
    send purpose
        [ ( "tag", E.string "Query" )
        , ( "db", E.string db )
        , ( "sql", E.string sql )
        , ( "params", E.list identity params )
        ]


{-| Settling drafts go once the schema has reloaded: unless typed over since -}
settle : Model -> Model
settle model =
    let
        reloading =
            List.any (\p -> List.member p [ PHeader, PReferences, PPrimitives, PEnumConsts ]) (Dict.values model.pending)
    in
    if List.isEmpty model.settling || reloading then
        model

    else
        { model
            | drafts =
                List.foldl
                    (\( key, typed ) ->
                        Dict.update key
                            (\d ->
                                if Maybe.map .text d == Just typed && Maybe.andThen .error d == Nothing then
                                    Nothing

                                else
                                    d
                            )
                    )
                    model.drafts
                    model.settling
            , settling = []
        }


dropPending : (Purpose -> Bool) -> Model -> Model
dropPending drop model =
    { model | pending = Dict.filter (\_ p -> not (drop p)) model.pending }


andThen : (Model -> ( Model, Cmd Msg )) -> ( Model, Cmd Msg ) -> ( Model, Cmd Msg )
andThen f ( model, cmd ) =
    let
        ( next, cmd2 ) =
            f model
    in
    ( next, Cmd.batch [ cmd, cmd2 ] )


currentDb : Model -> Maybe String
currentDb model =
    case model.route of
        InWorkspace source _ ->
            Just (Route.dbName source)

        _ ->
            Nothing


currentParams : Model -> Maybe Params
currentParams model =
    case model.route of
        InWorkspace _ p ->
            Just p

        _ ->
            Nothing


currentWorkspace : Model -> Maybe Workspace
currentWorkspace model =
    currentDb model |> Maybe.andThen (\db -> Dict.get db model.workspaces)


{-| The tab on screen while its file is not open -}
currentOpening : Model -> Maybe Opening
currentOpening model =
    currentDb model |> Maybe.andThen (\db -> Dict.get db model.opening)


setSourceField : SourceField -> String -> SourceForm -> SourceForm
setSourceField field value f =
    case field of
        OwnerField ->
            { f | owner = value }

        RepoField ->
            { f | repo = value }

        RefField ->
            { f | ref = value }


{-| The taxonomy repository's forks, asked for once, when an owner or repository field is
first entered -}
loadForks : Model -> ( Model, Cmd Msg )
loadForks model =
    if model.forks /= Nothing || List.member PForks (Dict.values model.pending) then
        ( model, Cmd.none )

    else
        send PForks [ ( "tag", E.string "Forks" ) ] model


{-| A repository's branches and tags, asked for once each -}
loadRefs : String -> String -> Model -> ( Model, Cmd Msg )
loadRefs owner repo model =
    let
        key =
            String.trim owner ++ "/" ++ String.trim repo
    in
    if String.trim owner == "" || String.trim repo == "" || Dict.member key model.refs || List.member (PRefs key) (Dict.values model.pending) then
        ( model, Cmd.none )

    else
        send (PRefs key) [ ( "tag", E.string "Refs" ), ( "owner", E.string (String.trim owner) ), ( "repo", E.string (String.trim repo) ) ] model


taxonomyOwnerAndName : Model -> ( String, String )
taxonomyOwnerAndName model =
    case String.split "/" model.taxonomyRepo of
        [ owner, repo ] ->
            ( owner, repo )

        _ ->
            ( model.taxonomyRepo, "" )


{-| A fork's default branch, from the list of forks; main for the taxonomy repository -}
defaultBranchOf : Model -> String -> String -> Maybe String
defaultBranchOf model owner repo =
    let
        same a b =
            String.toLower a == String.toLower b
    in
    if same (owner ++ "/" ++ repo) model.taxonomyRepo then
        Dict.get (owner ++ "/" ++ repo) model.refs |> Maybe.andThen (.branches >> List.head) |> Maybe.withDefault "main" |> Just

    else
        Maybe.withDefault [] model.forks
            |> List.filter (\fk -> same fk.owner owner && same fk.repo repo)
            |> List.head
            |> Maybe.map .defaultBranch


{-| What a field suggests, with a note on each: for the owner, the taxonomy repository's
owner, the person signed in and the owners of its forks; for the repository, the taxonomy
repository or the owner's fork of it; for the ref, the repository's branches, its default
first, then its tags. Once the person types, only the ones holding what they typed. -}
sourceSuggestions : Model -> SourceField -> List ( String, String )
sourceSuggestions model field =
    let
        f =
            model.sourceForm

        ( taxoOwner, taxoName ) =
            taxonomyOwnerAndName model

        same a b =
            String.toLower a == String.toLower b

        forks =
            Maybe.withDefault [] model.forks

        all =
            case field of
                OwnerField ->
                    ([ ( taxoOwner, "the taxonomy repository" ) ]
                        ++ (case model.gitHub of
                                Just user ->
                                    [ ( user.login, "you" ) ]

                                Nothing ->
                                    []
                           )
                        ++ List.map (\fk -> ( fk.owner, "has a fork" )) forks
                    )
                        |> uniqueBy (Tuple.first >> String.toLower)

                RepoField ->
                    (if same f.owner taxoOwner then
                        [ ( taxoName, "the taxonomy repository" ) ]

                     else
                        []
                    )
                        ++ (forks |> List.filter (\fk -> same fk.owner f.owner) |> List.map (\fk -> ( fk.repo, "fork of " ++ model.taxonomyRepo )))

                RefField ->
                    case Dict.get (String.trim f.owner ++ "/" ++ String.trim f.repo) model.refs of
                        Just r ->
                            List.indexedMap
                                (\i b ->
                                    ( b
                                    , if i == 0 then
                                        "default branch"

                                      else
                                        "branch"
                                    )
                                )
                                r.branches
                                ++ List.map (\t -> ( t, "tag" )) r.tags

                        Nothing ->
                            []

        typedText =
            String.toLower (String.trim (sourceFieldValue field f))
    in
    if f.typed then
        List.filter (\( v, _ ) -> String.contains typedText (String.toLower v)) all

    else
        all


{-| The suggestions a field's dropdown shows: none while it does not have the focus, and none
once what was typed is the one thing it suggests -}
shownSuggestions : Model -> SourceField -> List ( String, String )
shownSuggestions model field =
    let
        f =
            model.sourceForm

        all =
            sourceSuggestions model field |> List.take 50
    in
    if f.open /= Just field || (f.typed && List.map Tuple.first all == [ String.trim (sourceFieldValue field f) ]) then
        []

    else
        all


sourceFieldValue : SourceField -> SourceForm -> String
sourceFieldValue field f =
    case field of
        OwnerField ->
            f.owner

        RepoField ->
            f.repo

        RefField ->
            f.ref


uniqueBy : (a -> comparable) -> List a -> List a
uniqueBy key xs =
    List.foldl
        (\x ( seen, out ) ->
            if Set.member (key x) seen then
                ( seen, out )

            else
                ( Set.insert (key x) seen, x :: out )
        )
        ( Set.empty, [] )
        xs
        |> Tuple.second
        |> List.reverse


{-| What a link to GitHub names, as people share branches and pull requests:
https://github.com/{owner}/{repo}, with /tree/{ref} or not, or /pull/{n} -}
type GitHubLink
    = RepoLink String String (Maybe String)
    | PullLink String String Int


gitHubLink : String -> Maybe GitHubLink
gitHubLink text =
    let
        bare =
            String.trim text
                |> dropPrefix "https://"
                |> dropPrefix "http://"
                |> dropPrefix "www."
    in
    if String.startsWith "github.com/" bare then
        case List.filter ((/=) "") (String.split "/" (String.dropLeft (String.length "github.com/") bare)) of
            owner :: repo :: rest ->
                let
                    name =
                        if String.endsWith ".git" repo then
                            String.dropRight 4 repo

                        else
                            repo
                in
                case rest of
                    "tree" :: (_ :: _ as ref) ->
                        Just (RepoLink owner name (Just (String.join "/" ref)))

                    "pull" :: n :: _ ->
                        case String.toInt n of
                            Just number ->
                                Just (PullLink owner name number)

                            Nothing ->
                                Just (RepoLink owner name Nothing)

                    _ ->
                        Just (RepoLink owner name Nothing)

            _ ->
                Nothing

    else
        Nothing


dropPrefix : String -> String -> String
dropPrefix prefix s =
    if String.startsWith prefix s then
        String.dropLeft (String.length prefix) s

    else
        s


{-| A moment as yyyymmdd-hhmm in UTC, which makes a branch name unlikely to be taken -}
stamp : Time.Posix -> String
stamp t =
    let
        two n =
            String.padLeft 2 '0' (String.fromInt n)

        month =
            case Time.toMonth Time.utc t of
                Time.Jan -> 1
                Time.Feb -> 2
                Time.Mar -> 3
                Time.Apr -> 4
                Time.May -> 5
                Time.Jun -> 6
                Time.Jul -> 7
                Time.Aug -> 8
                Time.Sep -> 9
                Time.Oct -> 10
                Time.Nov -> 11
                Time.Dec -> 12
    in
    String.fromInt (Time.toYear Time.utc t)
        ++ two month
        ++ two (Time.toDay Time.utc t)
        ++ "-"
        ++ two (Time.toHour Time.utc t)
        ++ two (Time.toMinute Time.utc t)


{-| A workspace's title in its tab: main, or owner:branch for a fork (design doc, Workspaces) -}
gitHubTitle : Model -> { owner : String, repo : String, ref : String } -> String
gitHubTitle model g =
    if g.owner ++ "/" ++ g.repo == model.taxonomyRepo then
        g.ref

    else if Just g.repo == List.head (List.drop 1 (String.split "/" model.taxonomyRepo)) then
        g.owner ++ ":" ++ g.ref

    else
        g.owner ++ "/" ++ g.repo ++ ":" ++ g.ref


sourceTitle : Model -> Source -> String
sourceTitle model source =
    case source of
        GitHub g ->
            gitHubTitle model g

        Pull g ->
            (if g.owner ++ "/" ++ g.repo == model.taxonomyRepo then
                ""

             else
                g.owner ++ "/" ++ g.repo
            )
                ++ "#"
                ++ String.fromInt g.number

        Bundled ->
            "Master-OB-OpenAPI.yaml"

        _ ->
            ""


{-| Every tab's source, by database and in the tabs' order: open, loading or failed -}
tabSources : Model -> Dict String Source
tabSources model =
    Dict.union (Dict.map (\_ ws -> ws.source) model.workspaces) (Dict.map (\_ o -> o.source) model.opening)


{-| Forgets a tab, here and in the bridge, which discards its file even when still loading -}
dropTab : String -> Model -> ( Model, Cmd Msg )
dropTab db model =
    send PClose
        [ ( "tag", E.string "Close" ), ( "db", E.string db ) ]
        (dropPending ((==) (POpen db))
            { model | workspaces = Dict.remove db model.workspaces, opening = Dict.remove db model.opening }
        )


{-| Closes a tab. Closing the open one goes to the tab after it,
or the one before when it was last, or home when it was the only one. -}
closeWorkspace : String -> Model -> ( Model, Cmd Msg )
closeWorkspace db model =
    let
        dbs =
            Dict.keys (tabSources model)

        others =
            List.filter ((/=) db) dbs

        after =
            List.drop 1 (dropWhileNot db dbs) |> List.head

        next =
            case after of
                Just d ->
                    Just d

                Nothing ->
                    List.reverse others |> List.head

        ( closed, cmd ) =
            dropTab db model
    in
    if currentDb model == Just db then
        ( closed
        , Cmd.batch
            [ cmd
            , Nav.pushUrl model.key
                (next
                    |> Maybe.andThen (\d -> Dict.get d (tabSources model))
                    |> Maybe.map (\source -> Route.toString (InWorkspace source defaultParams))
                    |> Maybe.withDefault "/"
                )
            ]
        )

    else
        ( closed, cmd )


dropWhileNot : a -> List a -> List a
dropWhileNot x xs =
    case xs of
        [] ->
            []

        y :: rest ->
            if y == x then
                xs

            else
                dropWhileNot x rest


{-| Adds a tab for the source, or starts a failed one again, and loads its file into it. What
is on screen stays: showing the tab is the route's part. -}
openSource : Source -> String -> E.Value -> Model -> ( Model, Cmd Msg )
openSource source title sourceValue model =
    let
        db =
            Route.dbName source
    in
    send (POpen db)
        [ ( "tag", E.string "Open" ), ( "db", E.string db ), ( "source", sourceValue ) ]
        { model
            | opening = Dict.insert db { source = source, title = title, error = Nothing } model.opening
            , error = Nothing
        }


loadList : String -> String -> Model -> ( Model, Cmd Msg )
loadList db q model =
    let
        compiled =
            Search.compile (known db model) (Search.parse q)

        cleared =
            dropPending (\p -> p == PListPage || p == PListCount) model

        list =
            model.list
    in
    -- the rows and count on screen stay until the new ones arrive, so typing does not flash
    ( { cleared | list = { list | loading = True, compiled = compiled, error = Nothing, replacing = True } }, Cmd.none )
        |> andThen (query PListCount db (T.countSql compiled.where_) compiled.params)
        |> andThen (query PListPage db (T.pageSql compiled.where_ T.pageSize) (compiled.params ++ [ E.string "" ]))


loadMore : Model -> ( Model, Cmd Msg )
loadMore model =
    case ( currentDb model, List.reverse model.list.rows ) of
        ( Just db, last :: _ ) ->
            if model.list.loading || Just (List.length model.list.rows) == model.list.count then
                ( model, Cmd.none )

            else
                let
                    list =
                        model.list
                in
                query PListPage db (T.pageSql list.compiled.where_ T.pageSize) (list.compiled.params ++ [ E.string last.name ])
                    { model | list = { list | loading = True } }

        _ ->
            ( model, Cmd.none )


loadDetail : String -> Maybe String -> Model -> ( Model, Cmd Msg )
loadDetail db selected model =
    let
        cleared =
            -- drafts are kept per field, not per schema: another schema's form starts clean
            { model | detail = emptyDetail, usedBy = emptyUsedBy, example = emptyExample, definition = emptyDefinition, constraintForm = Nothing, enumerationChosen = Dict.empty, drafts = Dict.empty }
                |> dropPending
                    (\p ->
                        case p of
                            PHeader ->
                                True

                            PReferences ->
                                True

                            PPrimitives ->
                                True

                            PEnumConsts ->
                                True

                            PUsers _ ->
                                True

                            PExample ->
                                True

                            PDefinition ->
                                True

                            _ ->
                                False
                    )
    in
    case selected of
        Nothing ->
            query PSummary db summarySql [] cleared

        Just name ->
            ( cleared, Cmd.none )
                |> andThen (query PHeader db T.headerSql [ E.string name ])
                |> andThen (query PReferences db T.referencesSql [ E.string name ])
                |> andThen (query PPrimitives db T.primitivesSql [ E.string name ])
                |> andThen (query PEnumConsts db T.enumConstsSql [ E.string name ])


loadTab : String -> Params -> Model -> ( Model, Cmd Msg )
loadTab db p model =
    case ( p.tab, p.selected ) of
        ( Example, Just name ) ->
            if model.example.for == Just ( name, p.seed, model.example.depth ) then
                ( model, Cmd.none )

            else
                loadExample db name p.seed model

        ( OpenApi, Just name ) ->
            if model.definition.for == Just name then
                ( model, Cmd.none )

            else
                loadDefinition db name model

        ( UsedBy, Just name ) ->
            if model.usedBy.root == Just name then
                ( model, Cmd.none )

            else
                query (PUsers name) db T.usersSql [ E.string name ]
                    { model | usedBy = { emptyUsedBy | root = Just name } }

        _ ->
            ( model, Cmd.none )


loadExample : String -> String -> Int -> Model -> ( Model, Cmd Msg )
loadExample db name seed model =
    let
        example =
            model.example
    in
    send PExample
        [ ( "tag", E.string "Example" )
        , ( "db", E.string db )
        , ( "schema", E.string name )
        , ( "seed", E.int seed )
        , ( "depth", E.int example.depth )
        , ( "open", E.list (E.list E.string) example.opened )
        ]
        (dropPending ((==) PExample) { model | example = { example | for = Just ( name, seed, example.depth ), error = Nothing } })


loadDefinition : String -> String -> Model -> ( Model, Cmd Msg )
loadDefinition db name model =
    let
        definition =
            model.definition
    in
    send PDefinition
        [ ( "tag", E.string "Definition" )
        , ( "db", E.string db )
        , ( "schema", E.string name )
        ]
        (dropPending ((==) PDefinition) { model | definition = { definition | for = Just name, error = Nothing } })


{-| After a change: everything on screen again, in place. The list reloads as many rows as
it showed and the panels keep their content until the new rows arrive, so nothing jumps and
focus stays where it was. -}
refresh : Model -> ( Model, Cmd Msg )
refresh model =
    case ( currentDb model, currentParams model ) of
        ( Just db, Just p ) ->
            let
                list =
                    model.list

                compiled =
                    Search.compile (known db model) (Search.parse p.q)

                example =
                    model.example

                definition =
                    model.definition

                usedBy =
                    model.usedBy

                cleared =
                    dropPending (\x -> List.member x [ PListPage, PListCount, PHeader, PReferences, PPrimitives, PEnumConsts, PExample, PDefinition ]) model
            in
            ( { cleared
                | list = { list | compiled = compiled, loading = True, error = Nothing }
                , example = { example | for = Nothing }
                , definition = { definition | for = Nothing }
                , usedBy = { usedBy | root = Nothing, users = Dict.empty, open = Set.empty }
              }
            , Cmd.none
            )
                |> andThen (query PListCount db (T.countSql compiled.where_) compiled.params)
                |> andThen (query PListRefresh db (T.pageSql compiled.where_ (max T.pageSize (List.length list.rows))) (compiled.params ++ [ E.string "" ]))
                |> andThen
                    (\m ->
                        case p.selected of
                            Just name ->
                                ( m, Cmd.none )
                                    |> andThen (query PHeader db T.headerSql [ E.string name ])
                                    |> andThen (query PReferences db T.referencesSql [ E.string name ])
                                    |> andThen (query PPrimitives db T.primitivesSql [ E.string name ])
                                    |> andThen (query PEnumConsts db T.enumConstsSql [ E.string name ])

                            Nothing ->
                                query PSummary db summarySql [] m
                    )
                |> andThen (loadTab db p)
                |> andThen (reloadListMembers db)

        _ ->
            ( model, Cmd.none )


{-| After an edit, the members of the list's open objects and arrays load again; the old
ones stay on screen until they arrive -}
reloadListMembers : String -> Model -> ( Model, Cmd Msg )
reloadListMembers db model =
    if model.listTree.db /= db then
        ( model, Cmd.none )

    else
        model.listTree.open
            |> Set.toList
            |> List.filterMap (List.reverse >> List.head)
            |> Set.fromList
            |> Set.foldl
                (\name -> andThen (query (PListMembers db name) db T.membersSql [ E.string name ]))
                ( dropPending
                    (\x ->
                        case x of
                            PListMembers d _ ->
                                d == db

                            _ ->
                                False
                    )
                    model
                , Cmd.none
                )


known : String -> Model -> Search.Known
known db model =
    case Dict.get db model.workspaces of
        Just ws ->
            { problems = Dict.keys ws.problems, changed = ws.changed }

        Nothing ->
            { problems = [], changed = [] }


requestChanges : Model -> ( Model, Cmd Msg )
requestChanges model =
    case currentDb model of
        Just db ->
            send PChanges [ ( "tag", E.string "Changes" ), ( "db", E.string db ) ] (dropPending ((==) PChanges) model)

        Nothing ->
            ( model, Cmd.none )


{-| Asks for the edits that would make the workspace match what it is compared with, when
the Changes view compares it with something -}
requestCompare : Model -> ( Model, Cmd Msg )
requestCompare model =
    case model.route of
        InWorkspace source p ->
            case ( p.changes, p.compare ) of
                ( True, Just other ) ->
                    let
                        db =
                            Route.dbName source
                    in
                    send (PCompare db other)
                        [ ( "tag", E.string "Compare" )
                        , ( "db", E.string db )
                        , ( "otherDb", E.string (Route.dbName other) )
                        , ( "source", bridgeSource other )
                        ]
                        (dropPending isCompare model)

                _ ->
                    ( model, Cmd.none )

        _ ->
            ( model, Cmd.none )


isCompare : Purpose -> Bool
isCompare purpose =
    case purpose of
        PCompare _ _ ->
            True

        _ ->
            False


{-| A source as the bridge reads it; null for a file from disk, which cannot be read again -}
bridgeSource : Source -> E.Value
bridgeSource source =
    case source of
        Bundled ->
            E.object [ ( "kind", E.string "bundled" ) ]

        Local _ ->
            E.null

        GitHub g ->
            E.object [ ( "kind", E.string "github" ), ( "owner", E.string g.owner ), ( "repo", E.string g.repo ), ( "ref", E.string g.ref ) ]

        Pull g ->
            E.object [ ( "kind", E.string "pull" ), ( "owner", E.string g.owner ), ( "repo", E.string g.repo ), ( "number", E.int g.number ) ]


{-| The edits the one at i needs: it, and every edit it depends on, directly or not -}
withDependencies : List (List Int) -> Int -> List Int
withDependencies deps i =
    let
        depsOf j =
            List.drop j deps |> List.head |> Maybe.withDefault []

        grow set frontier =
            case frontier of
                [] ->
                    set

                j :: rest ->
                    let
                        new =
                            List.filter (\d -> not (Set.member d set)) (depsOf j)
                    in
                    grow (List.foldl Set.insert set new) (rest ++ new)
    in
    grow (Set.singleton i) [ i ] |> Set.toList


{-| The edits that go with the one at i: it, and every edit that depends on those, directly
or not -}
withDependents : List (List Int) -> Int -> List Int
withDependents deps i =
    let
        indexed =
            List.indexedMap Tuple.pair deps

        grow set =
            let
                more =
                    indexed
                        |> List.filter (\( j, ds ) -> not (Set.member j set) && List.any (\d -> Set.member d set) ds)
                        |> List.map Tuple.first
            in
            if List.isEmpty more then
                set

            else
                grow (List.foldl Set.insert set more)
    in
    grow (Set.singleton i) |> Set.toList


applyEdit : After -> Edit -> Model -> ( Model, Cmd Msg )
applyEdit after edit model =
    case currentDb model of
        Just db ->
            send (PApply after) [ ( "tag", E.string "Apply" ), ( "db", E.string db ), ( "edit", Edit.encode edit ) ] model

        Nothing ->
            ( model, Cmd.none )


suggest : SuggestFor -> String -> Relation -> String -> String -> Model -> ( Model, Cmd Msg )
suggest for parentKind relation self text model =
    suggestPage for parentKind relation self text Nothing model


{-| A page of suggestions: the first (a new text, whose answer replaces the list), or the
one after a cursor (appended as the list scrolls) -}
suggestPage : SuggestFor -> String -> Relation -> String -> String -> Maybe SuggestCursor -> Model -> ( Model, Cmd Msg )
suggestPage for parentKind relation self text after model =
    case currentDb model of
        Just db ->
            let
                ( later, name ) =
                    Maybe.withDefault ( -1, "" ) after
            in
            query
                (if after == Nothing then
                    PSuggest for

                 else
                    PSuggestMore for
                )
                db
                T.suggestSql
                [ Search.likePrefix text
                , E.string parentKind
                , E.string (Edit.relationToString relation)
                , Search.like text
                , E.string self
                , Search.likePrefix text
                , E.int later
                , E.string name
                ]
                (if after == Nothing then
                    -- a new text: answers for the old one are no use
                    dropPending (\p -> p == PSuggest for || p == PSuggestMore for) model

                 else
                    model
                )

        Nothing ->
            ( model, Cmd.none )


{-| A page of suggestions arrived: it replaces the list, or extends it as it scrolls. A full
page means there may be more, starting after its last row. -}
suggestionsArrived : SuggestFor -> Bool -> D.Value -> Model -> ( Model, Cmd Msg )
suggestionsArrived for append value model =
    let
        rows =
            rowsOf (D.map3 (\n k l -> ( n, k, l )) (D.field "name" D.string) (D.field "kind" D.string) (D.field "later" D.int)) value

        found =
            List.map (\( n, k, _ ) -> ( n, k )) rows

        next =
            if List.length rows < T.suggestPageSize then
                Nothing

            else
                List.reverse rows |> List.head |> Maybe.map (\( n, _, l ) -> ( l, n ))

        extend old new =
            if append then
                old ++ new

            else
                new
    in
    case ( for, model.picker, model.dialog ) of
        ( ForPicker, Just picker, _ ) ->
            ( { model | picker = Just { picker | suggestions = extend picker.suggestions found, next = next } }, Cmd.none )

        ( ForNew, _, Just (NewDialog d) ) ->
            ( { model | dialog = Just (NewDialog { d | suggestions = extend d.suggestions (List.filter (\( n, _ ) -> not (List.member n d.children)) found), next = next }) }, Cmd.none )

        _ ->
            ( model, Cmd.none )


{-| The next page when a list of suggestions is scrolled near its end -}
moreSuggestions : SuggestFor -> Scroll -> Model -> ( Model, Cmd Msg )
moreSuggestions for s model =
    if s.top + s.client < s.height - 100 then
        ( model, Cmd.none )

    else
        case ( for, model.picker, ( model.dialog, model.detail.header ) ) of
            ( ForPicker, Just picker, ( _, Just header ) ) ->
                case picker.next of
                    Just after ->
                        suggestPage ForPicker header.kind picker.relation header.name picker.text (Just after) { model | picker = Just { picker | next = Nothing } }

                    Nothing ->
                        ( model, Cmd.none )

            ( ForNew, _, ( Just (NewDialog d), _ ) ) ->
                case ( d.next, newRelation d ) of
                    ( Just after, Just relation ) ->
                        suggestPage ForNew d.kind relation "" d.query (Just after) { model | dialog = Just (NewDialog { d | next = Nothing }) }

                    _ ->
                        ( model, Cmd.none )

            _ ->
                ( model, Cmd.none )


{-| The search box changed: the URL takes the query, and the word being typed gets its
completions -}
searchUpdated : Search.Box -> Model -> ( Model, Cmd Msg )
searchUpdated box model =
    let
        m =
            { model | searchBox = box, trail = [], completionIndex = 0 } |> dropPending isSearchSuggest
    in
    setParams False (\p -> { p | q = Search.toQuery box }) m
        |> andThen
            (\m2 ->
                case ( Search.completion (Search.currentWord box.input), currentDb m2 ) of
                    ( Search.Offer found, _ ) ->
                        ( { m2 | completions = Search.withoutPresent box.pills found }, Cmd.none )

                    ( Search.Names prefix text, Just db ) ->
                        query (PSuggest (ForSearch prefix)) db T.namesSql [ Search.like text, Search.likePrefix text ] m2

                    _ ->
                        ( { m2 | completions = blankOffer box }, Cmd.none )
            )


{-| An empty search box offers the filters, but those its pills already use -}
blankOffer : Search.Box -> List ( String, String )
blankOffer box =
    if String.trim box.input == "" then
        Search.offerable box.pills

    else
        []


{-| The completions that still fit the word being typed: an answer for an earlier word
shows only while it still fits, until the answer for this one arrives -}
visibleCompletions : Model -> List ( String, String )
visibleCompletions model =
    let
        word =
            String.toLower (Search.currentWord model.searchBox.input)
    in
    if String.trim model.searchBox.input == "" then
        -- the filters an empty box offers (blankOffer)
        model.completions

    else if word == "" then
        []

    else
        List.filter (\( chosen, _ ) -> String.contains word (String.toLower chosen)) model.completions


isSearchSuggest : Purpose -> Bool
isSearchSuggest p =
    case p of
        PSuggest (ForSearch _) ->
            True

        _ ->
            False


{-| The relation new references of a kind use, when it has one choice -}
childRelation : String -> Maybe Relation
childRelation kind =
    case kind of
        "element" ->
            Just AllOf

        "item_type" ->
            Just AllOf

        "array" ->
            Just AllOf

        _ ->
            Nothing


{-| The relation a new schema's references use: for an array, how its items are chosen -}
newRelation : NewSchema -> Maybe Relation
newRelation d =
    if d.kind == "array" then
        Just d.itemsAre

    else
        childRelation d.kind


{-| The primitive a new item type is created with. One that composes an item type has its
primitives already, and declares more on its own page. -}
firstPrimitive : NewSchema -> Maybe String
firstPrimitive d =
    if d.kind == "item_type" && List.isEmpty d.children then
        d.primitive

    else
        Nothing


{-| Brings the loaded data in line with the route, loading only what changed -}
sync : Maybe Route -> Model -> ( Model, Cmd Msg )
sync old model =
    case model.route of
        InWorkspace source p ->
            let
                db =
                    Route.dbName source

                oldP =
                    case old of
                        Just (InWorkspace s2 p2) ->
                            if s2 == source then
                                Just p2

                            else
                                Nothing

                        _ ->
                            Nothing
            in
            if Dict.member db model.opening then
                -- its tab shows that it is loading, or why it could not
                ( model, Cmd.none )

            else if not (Dict.member db model.workspaces) then
                case source of
                    Local _ ->
                        ( { model | error = Just "That file was opened before the page reloaded, or in another browser tab. Open it again." }
                        , Nav.replaceUrl model.key "/"
                        )

                    _ ->
                        openSource source (sourceTitle model source) (bridgeSource source) model

            else
                ( if oldP == Nothing then
                    { model | trail = [] }

                  else
                    -- back to a step of the trail (the back button): the trail ends before it
                    { model | trail = takeWhile (\c -> c.q /= p.q || c.selected /= p.selected) model.trail }
                , Cmd.none
                )
                    |> andThen
                        (\m ->
                            if Maybe.map .q oldP /= Just p.q then
                                loadList db
                                    p.q
                                    (-- the box's own edits are already in the URL; others (drilling, back) refill it
                                     if Search.toQuery m.searchBox == p.q then
                                        m

                                     else
                                        { m | searchBox = Search.fromQuery p.q, completions = [] }
                                    )

                            else
                                ( m, Cmd.none )
                        )
                    |> andThen
                        (\m ->
                            if Maybe.map .selected oldP /= Just p.selected then
                                loadDetail db p.selected m

                            else
                                ( m, Cmd.none )
                        )
                    |> andThen (loadTab db p)
                    |> andThen
                        (\m ->
                            if p.changes && (Maybe.map .changes oldP /= Just True || m.changes == Nothing) then
                                requestChanges { m | confirmRevert = Nothing }

                            else
                                ( m, Cmd.none )
                        )
                    |> andThen
                        (\m ->
                            let
                                shown =
                                    Maybe.map (\c -> ( c.db, Just c.with )) m.compared == Just ( db, p.compare )
                            in
                            if p.changes && p.compare /= Nothing && (Maybe.map .compare oldP /= Just p.compare || Maybe.map .changes oldP /= Just True || not shown) then
                                requestCompare
                                    (if shown then
                                        m

                                     else
                                        { m | unticked = [], compareError = Nothing }
                                    )

                            else
                                ( m, Cmd.none )
                        )

        Home ->
            loadPulls model

        _ ->
            ( model, Cmd.none )


{-| The taxonomy repository's open pull requests, for the start screen: asked for once a
page load -}
loadPulls : Model -> ( Model, Cmd Msg )
loadPulls model =
    if model.pulls /= Nothing || List.member PPulls (Dict.values model.pending) then
        ( model, Cmd.none )

    else
        send PPulls [ ( "tag", E.string "Pulls" ) ] model


{-| Gives a workspace a new source, which a save to a new branch or a new pull request does:
it is known by its source, here and in the bridge, and the URL follows when it is the open
one. A tab that already has that source is closed first. Its changes are counted
again after, once the bridge knows it by its new name. -}
moveWorkspace : String -> Source -> Model -> ( Model, Cmd Msg )
moveWorkspace db source model =
    let
        to =
            Route.dbName source
    in
    case Dict.get db model.workspaces of
        Nothing ->
            ( model, Cmd.none )

        Just ws ->
            if to == db then
                requestChanges model

            else
                (if Dict.member to (tabSources model) then
                    dropTab to model

                 else
                    ( model, Cmd.none )
                )
                    |> andThen
                        (send PRename [ ( "tag", E.string "Rename" ), ( "db", E.string db ), ( "to", E.string to ) ])
                    |> andThen
                        (\m ->
                            let
                                moved =
                                    { m
                                        | workspaces =
                                            Dict.insert to
                                                { ws | source = source, title = sourceTitle m source }
                                                (Dict.remove db m.workspaces)
                                    }
                            in
                            case m.route of
                                InWorkspace s p ->
                                    if Route.dbName s == db then
                                        -- the route changes at once, so answers on their way find
                                        -- the workspace, and the URL change after reloads nothing
                                        ( { moved | route = InWorkspace source p }
                                        , Nav.replaceUrl m.key (Route.toString (InWorkspace source p))
                                        )

                                    else
                                        ( moved, Cmd.none )

                                _ ->
                                    ( moved, Cmd.none )
                        )


{-| The pull request bar's facts, asked for again: after signing in, which tells whether
one can merge, and on Refresh -}
refreshPull : Model -> ( Model, Cmd Msg )
refreshPull model =
    case ( currentDb model, currentWorkspace model |> Maybe.andThen .pull ) of
        ( Just db, Just pr ) ->
            send (PPull db) [ ( "tag", E.string "Pull" ), ( "repo", E.string pr.repo ), ( "number", E.int pr.number ) ] model

        _ ->
            ( model, Cmd.none )


{-| Changes the URL's parameters; the URL change then loads what is needed -}
setParams : Bool -> (Params -> Params) -> Model -> ( Model, Cmd Msg )
setParams push f model =
    case model.route of
        InWorkspace source p ->
            ( model
            , (if push then
                Nav.pushUrl

               else
                Nav.replaceUrl
              )
                model.key
                (Route.toString (InWorkspace source (f p)))
            )

        _ ->
            ( model, Cmd.none )



-- UPDATE


type alias Scroll =
    { top : Float, height : Float, client : Float }


type Msg
    = UrlRequested Browser.UrlRequest
    | UrlChanged Url
    | FromBridge D.Value
    | OpenBundled
    | PickFile
    | CloseWorkspace String
    | OpenAgain Source
    | SourceInput SourceField String
    | SourceFocus SourceField
    | SourceBlur
    | SourceKey SourceField String
    | SourcePick SourceField String
    | OpenGitHubSource
    | InCompareForm Msg
    | OpenSignIn
    | SetToken String
    | SignIn
    | SignOut
    | OpenSave
    | SaveFormAt Time.Posix
    | SetSaveOnto Bool
    | SetSaveBranch String
    | SetSaveMessage String
    | SaveToGitHub
    | OpenPullDialog String
    | SetPullTitle String
    | CreatePull
    | RefreshPull
    | OpenReview String
    | SetReviewBody String
    | SubmitReview
    | OpenMerge
    | MergePull
    | FilePicked File
    | FileRead String String
    | SearchChanged String
    | SearchKey String
    | AcceptCompletion String
    | RemovePill Int
    | CloseCompletions
    | ListScrolled Scroll
    | SuggestionsScrolled SuggestFor Scroll
    | Select String
    | Drill String String
    | SearchFor String
    | GoCrumb Int
    | SetTab Tab
    | ToggleUsers String
    | ToggleListMembers (List String)
    | SearchFocused
    | OpenLevel
    | OpenExampleAt (List String)
    | DeliverDefinition String
    | ToggleFold Int
    | FocusSearch
    | Ignored
    | Shuffle
    | NewSeed Int
    | Deliver String
    | ExportYaml String
    | ToggleExportMenu
    | DismissError
    | ToggleEditing
    | DraftChanged Field String
    | CommitDraft Field
    | RevertDraft Field
    | ApplyEdit After Edit
    | AddFreeEnumConst String String
    | SetPrimitive Edit.Property
    | ChooseFormat String Bool (Maybe Edit.Property)
    | OpenConstraint String String String
    | ConstraintFormChanged ConstraintForm
    | SubmitConstraint
    | CancelConstraint
    | Undo
    | Redo
    | OpenPicker Relation
    | PickerText String
    | ClosePicker
    | OpenRename
    | OpenDelete
    | OpenNew
    | DialogText String
    | NewKind String
    | NewPrimitive String
    | NewQuery String
    | NewItemsAre Relation
    | NewAddChild String
    | NewRemoveChild String
    | ConfirmDialog
    | CloseDialog
    | ShowChanges Bool
    | ShowEdits Bool
    | ChooseCompare CompareChoice
    | ToggleCompared Int
    | BringIn
    | AskRevert Int
    | ConfirmRevert
    | CancelRevert
    | CopyLog (List String)


update : Msg -> Model -> ( Model, Cmd Msg )
update msg model =
    case msg of
        UrlRequested (Browser.Internal url) ->
            ( model, Nav.pushUrl model.key (Url.toString url) )

        UrlRequested (Browser.External href) ->
            ( model, Nav.load href )

        UrlChanged url ->
            sync (Just model.route) { model | route = Route.fromUrl url }

        FromBridge value ->
            case D.decodeValue (D.map2 Tuple.pair (D.field "id" D.int) (D.field "tag" D.string)) value of
                Ok ( id, tag ) ->
                    case Dict.get id model.pending of
                        Just purpose ->
                            respond purpose tag value { model | pending = Dict.remove id model.pending }
                                |> Tuple.mapFirst settle

                        Nothing ->
                            ( model, Cmd.none )

                Err _ ->
                    ( model, Cmd.none )

        SourceInput field value ->
            let
                f =
                    model.sourceForm
            in
            case gitHubLink value of
                Just (PullLink owner repo number) ->
                    -- a pasted link to a pull request opens it, or compares with it
                    if f.compare then
                        update (ChooseCompare (CompareWith (Pull { owner = owner, repo = repo, number = number }))) { model | sourceForm = { f | open = Nothing } }

                    else
                        ( { model | sourceForm = { f | open = Nothing } }
                        , Nav.pushUrl model.key (Route.toString (InWorkspace (Pull { owner = owner, repo = repo, number = number }) defaultParams))
                        )

                Just (RepoLink owner repo ref) ->
                    -- a pasted link fills all three
                    ( { model
                        | sourceForm =
                            { f
                                | owner = owner
                                , repo = repo
                                , ref = Maybe.withDefault (defaultBranchOf model owner repo |> Maybe.withDefault f.ref) ref
                                , open = Nothing
                                , typed = False
                            }
                      }
                    , Cmd.none
                    )
                        |> andThen (loadRefs owner repo)

                Nothing ->
                    ( { model | sourceForm = setSourceField field value { f | open = Just field, typed = True, index = 0 } }, Cmd.none )

        SourceFocus field ->
            let
                f =
                    model.sourceForm
            in
            -- nothing is highlighted on entering, so Enter opens what the fields hold; typing or
            -- an arrow highlights a suggestion
            ( { model | sourceForm = { f | open = Just field, typed = False, index = -1 } }, Cmd.none )
                |> andThen
                    (\m ->
                        case field of
                            RefField ->
                                loadRefs f.owner f.repo m

                            _ ->
                                loadForks m
                    )

        SourceBlur ->
            let
                f =
                    model.sourceForm
            in
            ( { model | sourceForm = { f | open = Nothing } }, Cmd.none )

        SourceKey field key ->
            let
                f =
                    model.sourceForm

                shown =
                    shownSuggestions model field

                n =
                    List.length shown
            in
            case key of
                "ArrowDown" ->
                    ( { model | sourceForm = { f | open = Just field, index = modBy (max 1 n) (f.index + 1) } }, Cmd.none )

                "ArrowUp" ->
                    ( { model
                        | sourceForm =
                            { f
                                | open = Just field
                                , index =
                                    if f.index <= 0 then
                                        n - 1

                                    else
                                        f.index - 1
                            }
                      }
                    , Cmd.none
                    )

                "Escape" ->
                    ( { model | sourceForm = { f | open = Nothing } }, Cmd.none )

                "Enter" ->
                    case ( f.index >= 0, List.drop f.index shown |> List.head ) of
                        ( True, Just ( value, _ ) ) ->
                            update (SourcePick field value) model

                        _ ->
                            update OpenGitHubSource model

                _ ->
                    ( model, Cmd.none )

        SourcePick field value ->
            let
                f =
                    { model | sourceForm = setSourceField field value model.sourceForm }.sourceForm

                -- an owner with one repository, such as a fork, fills it in, and a repository
                -- its default branch
                withRepo =
                    case ( field, sourceSuggestions { model | sourceForm = { f | typed = False } } RepoField ) of
                        ( OwnerField, [ ( repo, _ ) ] ) ->
                            { f | repo = repo }

                        _ ->
                            f

                withRef =
                    if field == RefField then
                        withRepo

                    else
                        { withRepo | ref = defaultBranchOf model withRepo.owner withRepo.repo |> Maybe.withDefault withRepo.ref }
            in
            ( { model | sourceForm = { withRef | open = Nothing, typed = False, index = 0 } }, Cmd.none )
                |> andThen (loadRefs withRef.owner withRef.repo)

        OpenGitHubSource ->
            let
                f =
                    model.sourceForm

                g =
                    { owner = String.trim f.owner, repo = String.trim f.repo, ref = String.trim f.ref }
            in
            if f.compare then
                if g.owner == "" || g.repo == "" || g.ref == "" then
                    ( { model | compareError = Just "Fill in the owner, the repository and the ref to compare with." }, Cmd.none )

                else
                    update (ChooseCompare (CompareWith (GitHub g))) { model | sourceForm = { f | open = Nothing } }

            else if g.owner == "" || g.repo == "" || g.ref == "" then
                ( { model | error = Just "Fill in the owner, the repository and the ref to open from GitHub." }, Cmd.none )

            else
                ( { model | sourceForm = { f | open = Nothing }, error = Nothing }
                , Nav.pushUrl model.key (Route.toString (InWorkspace (GitHub g) defaultParams))
                )

        InCompareForm inner ->
            -- Compare with's fields work as the start screen's: its form stands in for the
            -- start screen's while the message is handled
            let
                swap m =
                    { m | sourceForm = m.compareForm, compareForm = m.sourceForm }
            in
            update inner (swap model) |> Tuple.mapFirst swap

        OpenSignIn ->
            ( { model | dialog = Just (SignInDialog { token = "", error = Nothing, checking = False, andThen = Nothing }) }, Cmd.none )

        SetToken token ->
            case model.dialog of
                Just (SignInDialog d) ->
                    ( { model | dialog = Just (SignInDialog { d | token = token, error = Nothing }) }, Cmd.none )

                _ ->
                    ( model, Cmd.none )

        SignIn ->
            case model.dialog of
                Just (SignInDialog d) ->
                    if String.trim d.token == "" then
                        ( { model | dialog = Just (SignInDialog { d | error = Just "Paste a token first." }) }, Cmd.none )

                    else
                        send PSignIn
                            [ ( "tag", E.string "SignIn" ), ( "token", E.string d.token ) ]
                            { model | dialog = Just (SignInDialog { d | checking = True, error = Nothing }) }

                _ ->
                    ( model, Cmd.none )

        SignOut ->
            send PSignOut [ ( "tag", E.string "SignOut" ) ] { model | gitHub = Nothing }

        OpenSave ->
            if model.gitHub == Nothing then
                ( { model | dialog = Just (SignInDialog { token = "", error = Nothing, checking = False, andThen = Just OpenSave }) }, Cmd.none )

            else
                ( model, Task.perform SaveFormAt Time.now )

        SaveFormAt now ->
            ( { model
                | dialog =
                    Just
                        (SaveDialog
                            { onto = (currentWorkspace model |> Maybe.andThen (commitsOnto model)) /= Nothing
                            , branch = "taxonomy-edits-" ++ stamp now
                            , message =
                                case Maybe.map .log model.changes of
                                    Just [ only ] ->
                                        only

                                    _ ->
                                        "Update the taxonomy"
                            , saving = False
                            , error = Nothing
                            , saved = Nothing
                            }
                        )
              }
            , Cmd.none
            )

        SetSaveOnto onto ->
            case model.dialog of
                Just (SaveDialog d) ->
                    ( { model | dialog = Just (SaveDialog { d | onto = onto, error = Nothing }) }, Cmd.none )

                _ ->
                    ( model, Cmd.none )

        OpenPullDialog title ->
            if model.gitHub == Nothing then
                ( { model | dialog = Just (SignInDialog { token = "", error = Nothing, checking = False, andThen = Just (OpenPullDialog title) }) }, Cmd.none )

            else
                ( { model | dialog = Just (PullDialog { title = title, opening = False, error = Nothing }) }, Cmd.none )

        SetPullTitle title ->
            case model.dialog of
                Just (PullDialog d) ->
                    ( { model | dialog = Just (PullDialog { d | title = title, error = Nothing }) }, Cmd.none )

                _ ->
                    ( model, Cmd.none )

        CreatePull ->
            case ( model.dialog, currentDb model ) of
                ( Just (PullDialog d), Just db ) ->
                    if String.trim d.title == "" then
                        ( { model | dialog = Just (PullDialog { d | error = Just "The title cannot be empty." }) }, Cmd.none )

                    else if d.opening then
                        ( model, Cmd.none )

                    else
                        send POpenPull
                            [ ( "tag", E.string "OpenPull" ), ( "db", E.string db ), ( "title", E.string d.title ) ]
                            { model | dialog = Just (PullDialog { d | opening = True, error = Nothing }) }

                _ ->
                    ( model, Cmd.none )

        RefreshPull ->
            refreshPull model

        OpenReview event ->
            if model.gitHub == Nothing then
                ( { model | dialog = Just (SignInDialog { token = "", error = Nothing, checking = False, andThen = Just (OpenReview event) }) }, Cmd.none )

            else
                ( { model | dialog = Just (ReviewDialog { event = event, body = "", sending = False, error = Nothing }) }, Cmd.none )

        SetReviewBody body ->
            case model.dialog of
                Just (ReviewDialog d) ->
                    ( { model | dialog = Just (ReviewDialog { d | body = body, error = Nothing }) }, Cmd.none )

                _ ->
                    ( model, Cmd.none )

        SubmitReview ->
            case ( model.dialog, currentWorkspace model |> Maybe.andThen .pull ) of
                ( Just (ReviewDialog d), Just pr ) ->
                    if d.event == "REQUEST_CHANGES" && String.trim d.body == "" then
                        ( { model | dialog = Just (ReviewDialog { d | error = Just "Say what should change." }) }, Cmd.none )

                    else if d.sending then
                        ( model, Cmd.none )

                    else
                        send PPullAction
                            [ ( "tag", E.string "Review" ), ( "repo", E.string pr.repo ), ( "number", E.int pr.number ), ( "event", E.string d.event ), ( "body", E.string d.body ) ]
                            { model | dialog = Just (ReviewDialog { d | sending = True, error = Nothing }) }

                _ ->
                    ( model, Cmd.none )

        OpenMerge ->
            ( { model | dialog = Just (MergeDialog { sending = False, error = Nothing }) }, Cmd.none )

        MergePull ->
            case ( model.dialog, currentDb model, currentWorkspace model |> Maybe.andThen .pull ) of
                ( Just (MergeDialog d), Just db, Just pr ) ->
                    if d.sending then
                        ( model, Cmd.none )

                    else
                        send PPullAction
                            [ ( "tag", E.string "Merge" ), ( "db", E.string db ), ( "repo", E.string pr.repo ), ( "number", E.int pr.number ) ]
                            { model | dialog = Just (MergeDialog { d | sending = True, error = Nothing }) }

                _ ->
                    ( model, Cmd.none )

        SetSaveBranch branch ->
            case model.dialog of
                Just (SaveDialog d) ->
                    ( { model | dialog = Just (SaveDialog { d | branch = branch, error = Nothing }) }, Cmd.none )

                _ ->
                    ( model, Cmd.none )

        SetSaveMessage message ->
            case model.dialog of
                Just (SaveDialog d) ->
                    ( { model | dialog = Just (SaveDialog { d | message = message, error = Nothing }) }, Cmd.none )

                _ ->
                    ( model, Cmd.none )

        SaveToGitHub ->
            case ( model.dialog, currentDb model ) of
                ( Just (SaveDialog d), Just db ) ->
                    if (not d.onto && String.trim d.branch == "") || String.trim d.message == "" then
                        ( { model | dialog = Just (SaveDialog { d | error = Just "The branch and the commit message cannot be empty." }) }, Cmd.none )

                    else if d.saving || d.saved /= Nothing then
                        ( model, Cmd.none )

                    else
                        send PSave
                            [ ( "tag", E.string "Save" )
                            , ( "db", E.string db )
                            , ( "onto", E.bool d.onto )
                            , ( "branch", E.string d.branch )
                            , ( "message", E.string d.message )
                            ]
                            { model | dialog = Just (SaveDialog { d | saving = True, error = Nothing }) }

                _ ->
                    ( model, Cmd.none )

        CloseWorkspace db ->
            case Dict.get db model.workspaces of
                Just ws ->
                    if ws.unsaved > 0 then
                        ( { model | dialog = Just (CloseWorkspaceDialog { db = db, title = ws.title, changes = ws.unsaved }) }, Cmd.none )

                    else
                        closeWorkspace db model

                Nothing ->
                    -- still loading, or failed to: nothing to lose
                    closeWorkspace db model

        OpenAgain source ->
            openSource source (sourceTitle model source) (bridgeSource source) model

        OpenBundled ->
            ( model, Nav.pushUrl model.key (Route.toString (InWorkspace Bundled defaultParams)) )

        PickFile ->
            ( model, File.Select.file [ ".yaml", ".yml", "application/yaml", "text/yaml" ] FilePicked )

        FilePicked file ->
            ( model, Task.perform (FileRead (File.name file)) (File.toString file) )

        FileRead name text ->
            let
                source =
                    Local model.nextLocal
            in
            openSource source
                (name ++ " (local)")
                (E.object [ ( "kind", E.string "text" ), ( "text", E.string text ) ])
                { model | nextLocal = model.nextLocal + 1 }
                |> andThen (\m -> ( m, Nav.pushUrl m.key (Route.toString (InWorkspace source defaultParams)) ))

        SearchChanged input ->
            searchUpdated (Search.typed model.searchBox.pills input) model

        SearchKey key ->
            let
                n =
                    List.length (visibleCompletions model)
            in
            case key of
                "ArrowDown" ->
                    ( { model | completionIndex = modBy (max 1 n) (model.completionIndex + 1) }, Cmd.none )

                "ArrowUp" ->
                    ( { model | completionIndex = modBy (max 1 n) (model.completionIndex - 1) }, Cmd.none )

                "Escape" ->
                    ( { model | completions = [] }, Cmd.none )

                "Backspace" ->
                    case Search.backspace model.searchBox of
                        Just box ->
                            searchUpdated box model

                        Nothing ->
                            ( model, Cmd.none )

                _ ->
                    -- Enter and Tab take the highlighted completion
                    case List.drop model.completionIndex (visibleCompletions model) |> List.head of
                        Just ( chosen, _ ) ->
                            update (AcceptCompletion chosen) model

                        Nothing ->
                            ( model, Cmd.none )

        AcceptCompletion chosen ->
            searchUpdated (Search.typed model.searchBox.pills (Search.accept model.searchBox.input chosen)) model

        RemovePill i ->
            searchUpdated (Search.remove i model.searchBox) model

        SearchFocused ->
            ( { model | completions = blankOffer model.searchBox, completionIndex = 0 }, Cmd.none )

        CloseCompletions ->
            ( { model | completions = [] } |> dropPending isSearchSuggest, Cmd.none )

        SuggestionsScrolled for s ->
            moreSuggestions for s model

        ListScrolled s ->
            if s.top + s.client >= s.height - 300 then
                loadMore model

            else
                ( model, Cmd.none )

        Select name ->
            -- picking a schema shows it, so the Changes view closes
            setParams True (\p -> { p | selected = Just name, changes = False, compare = Nothing }) model

        Drill q name ->
            case currentParams model of
                Just p ->
                    setParams True
                        (\p2 -> { p2 | q = q, selected = Just name })
                        { model
                            | trail =
                                model.trail
                                    ++ [ { label = Maybe.withDefault (searchLabel p.q) p.selected, q = p.q, selected = p.selected } ]
                        }

                Nothing ->
                    ( model, Cmd.none )

        SearchFor q ->
            setParams True (\p -> { p | q = q, selected = Nothing }) model

        GoCrumb i ->
            case List.drop i model.trail of
                crumb :: _ ->
                    setParams True (\p -> { p | q = crumb.q, selected = crumb.selected }) { model | trail = List.take i model.trail }

                [] ->
                    ( model, Cmd.none )

        SetTab tab ->
            setParams False (\p -> { p | tab = tab }) model

        ToggleListMembers path ->
            case currentDb model of
                Just db ->
                    let
                        tree =
                            if model.listTree.db == db then
                                model.listTree

                            else
                                { db = db, members = Dict.empty, open = Set.empty }

                        name =
                            List.reverse path |> List.head |> Maybe.withDefault ""
                    in
                    if Set.member path tree.open then
                        ( { model | listTree = { tree | open = Set.remove path tree.open } }, Cmd.none )

                    else
                        let
                            opened =
                                { model | listTree = { tree | open = Set.insert path tree.open } }
                        in
                        if Dict.member name tree.members then
                            ( opened, Cmd.none )

                        else
                            query (PListMembers db name) db T.membersSql [ E.string name ] opened

                Nothing ->
                    ( model, Cmd.none )

        ToggleUsers name ->
            let
                usedBy =
                    model.usedBy
            in
            if Set.member name usedBy.open then
                ( { model | usedBy = { usedBy | open = Set.remove name usedBy.open } }, Cmd.none )

            else
                let
                    opened =
                        { model | usedBy = { usedBy | open = Set.insert name usedBy.open } }
                in
                case ( Dict.member name usedBy.users, currentDb model ) of
                    ( False, Just db ) ->
                        query (PUsers name) db T.usersSql [ E.string name ] opened

                    _ ->
                        ( opened, Cmd.none )

        FocusSearch ->
            ( model, Task.attempt (\_ -> Ignored) (Dom.focus "search") )

        Ignored ->
            ( model, Cmd.none )

        OpenLevel ->
            case ( currentDb model, currentParams model ) of
                ( Just db, Just p ) ->
                    case p.selected of
                        Just name ->
                            let
                                example =
                                    model.example
                            in
                            loadExample db name p.seed { model | example = { example | depth = example.depth + 1 } }

                        Nothing ->
                            ( model, Cmd.none )

                _ ->
                    ( model, Cmd.none )

        ToggleFold i ->
            let
                definition =
                    model.definition

                toggle =
                    if Set.member i definition.unfolded then
                        Set.remove

                    else
                        Set.insert
            in
            ( { model | definition = { definition | unfolded = toggle i definition.unfolded } }, Cmd.none )

        DeliverDefinition how ->
            case ( currentDb model, currentParams model |> Maybe.andThen .selected ) of
                ( Just db, Just name ) ->
                    send (PDeliver ("definition-" ++ how))
                        [ ( "tag", E.string "Definition" )
                        , ( "db", E.string db )
                        , ( "schema", E.string name )
                        , ( "deliver", E.string how )
                        ]
                        model

                _ ->
                    ( model, Cmd.none )

        OpenExampleAt path ->
            case ( currentDb model, currentParams model ) of
                ( Just db, Just p ) ->
                    case p.selected of
                        Just name ->
                            let
                                example =
                                    model.example
                            in
                            loadExample db name p.seed { model | example = { example | opened = path :: example.opened } }

                        Nothing ->
                            ( model, Cmd.none )

                _ ->
                    ( model, Cmd.none )

        Shuffle ->
            ( model, Random.generate NewSeed (Random.int 2 999999) )

        NewSeed seed ->
            setParams False (\p -> { p | seed = seed }) model

        Deliver how ->
            case ( currentDb model, currentParams model ) of
                ( Just db, Just { selected, seed } ) ->
                    case selected of
                        Just name ->
                            send (PDeliver how)
                                [ ( "tag", E.string "Example" )
                                , ( "db", E.string db )
                                , ( "schema", E.string name )
                                , ( "seed", E.int seed )
                                , ( "depth", E.null )
                                , ( "deliver", E.string how )
                                ]
                                { model | status = Just "Generating the whole example…" }

                        Nothing ->
                            ( model, Cmd.none )

                _ ->
                    ( model, Cmd.none )

        ExportYaml form ->
            case currentDb model of
                Just db ->
                    send (PDeliver "export")
                        [ ( "tag", E.string "Export" )
                        , ( "db", E.string db )
                        , ( "form", E.string form )
                        , ( "deliver", E.string "download" )
                        , ( "filename"
                          , E.string
                                (if form == "core" then
                                    "Master-OB-OpenAPI.core.yaml"

                                 else
                                    "Master-OB-OpenAPI.yaml"
                                )
                          )
                        ]
                        { model | exportMenu = False }

                Nothing ->
                    ( model, Cmd.none )

        ToggleExportMenu ->
            ( { model | exportMenu = not model.exportMenu }, Cmd.none )

        DismissError ->
            ( { model | error = Nothing }, Cmd.none )

        ToggleEditing ->
            let
                toggled =
                    { model | editing = not model.editing, picker = Nothing }
            in
            if toggled.editing then
                -- editing happens in Details, so Edit opens it, as a tab click would
                setParams False (\p -> { p | tab = Details }) toggled

            else
                ( toggled, Cmd.none )

        DraftChanged field text ->
            ( { model | drafts = Dict.insert (fieldKey field) { text = text, error = Nothing } model.drafts }, Cmd.none )

        CommitDraft field ->
            case Dict.get (fieldKey field) model.drafts of
                Just draft ->
                    case fieldEdit model field draft.text of
                        Just ( current, edit ) ->
                            if draft.text == current then
                                ( { model | drafts = Dict.remove (fieldKey field) model.drafts }, Cmd.none )

                            else
                                applyEdit (AfterDraft (fieldKey field)) edit model

                        Nothing ->
                            ( model, Cmd.none )

                Nothing ->
                    ( model, Cmd.none )

        RevertDraft field ->
            ( { model | drafts = Dict.remove (fieldKey field) model.drafts }, Cmd.none )

        ApplyEdit after edit ->
            applyEdit after edit model

        AddFreeEnumConst field jsonType ->
            let
                textOf f =
                    Dict.get (fieldKey f) model.drafts |> Maybe.map .text |> Maybe.withDefault ""

                constText =
                    String.trim (textOf (FNewConst field))
            in
            case ( parseConst jsonType constText, model.detail.header ) of
                ( Ok const, Just header ) ->
                    applyEdit (AfterNewEnumConst field)
                        (Edit.UpsertEnumConst header.name
                            { field = field, const = const, title = textOf (FNewTitle field), description = textOf (FNewDescription field) }
                        )
                        model

                ( Err why, _ ) ->
                    ( { model | drafts = Dict.insert (fieldKey (FNewConst field)) { text = constText, error = Just why } model.drafts }, Cmd.none )

                _ ->
                    ( model, Cmd.none )

        SetPrimitive property ->
            case model.detail.header of
                Just header ->
                    applyEdit AfterPlain (Edit.UpsertItemTypeProperty header.name property) model

                Nothing ->
                    ( model, Cmd.none )

        ChooseFormat prop enumeration property ->
            let
                chosen =
                    { model | enumerationChosen = Dict.insert prop enumeration model.enumerationChosen }
            in
            case property of
                Just q ->
                    update (SetPrimitive q) chosen

                Nothing ->
                    ( chosen, Cmd.none )

        OpenConstraint field const prop ->
            ( { model | constraintForm = Just { field = field, const = const, prop = prop, format = Nothing, pattern = "", error = Nothing } }, Cmd.none )

        ConstraintFormChanged form ->
            ( { model | constraintForm = Just { form | error = Nothing } }, Cmd.none )

        CancelConstraint ->
            ( { model | constraintForm = Nothing }, Cmd.none )

        SubmitConstraint ->
            case ( model.constraintForm, model.detail.header ) of
                ( Just form, Just header ) ->
                    let
                        pattern =
                            String.trim form.pattern
                    in
                    if form.format == Nothing && pattern == "" then
                        ( { model | constraintForm = Just { form | error = Just "Enter a pattern, or choose date or date-time." } }, Cmd.none )

                    else
                        applyEdit AfterConstraint
                            (Edit.UpsertEnumConstProp header.name
                                form.field
                                (constValue form.const)
                                { prop = form.prop
                                , format = form.format
                                , pattern =
                                    if form.format == Nothing then
                                        Just pattern

                                    else
                                        Nothing
                                }
                            )
                            model

                _ ->
                    ( model, Cmd.none )

        Undo ->
            history "Undo" model

        Redo ->
            history "Redo" model

        OpenPicker relation ->
            case model.detail.header of
                Just header ->
                    suggest ForPicker header.kind relation header.name "" { model | picker = Just { relation = relation, text = "", suggestions = [], next = Nothing, error = Nothing } }

                Nothing ->
                    ( model, Cmd.none )

        PickerText text ->
            case ( model.picker, model.detail.header ) of
                ( Just picker, Just header ) ->
                    suggest ForPicker header.kind picker.relation header.name text { model | picker = Just { picker | text = text, error = Nothing } }

                _ ->
                    ( model, Cmd.none )

        ClosePicker ->
            ( { model | picker = Nothing }, Cmd.none )

        OpenRename ->
            openDialog (\h -> RenameDialog { name = h.name, text = h.name, users = Nothing, error = Nothing }) model

        OpenDelete ->
            openDialog (\h -> DeleteDialog { name = h.name, users = Nothing, error = Nothing }) model

        OpenNew ->
            ( { model | dialog = Just (NewDialog { kind = "element", name = "", children = [], query = "", suggestions = [], next = Nothing, itemsAre = AllOf, primitive = Nothing, error = Nothing }) }, Cmd.none )
                |> andThen (newSuggestions "")

        DialogText text ->
            case model.dialog of
                Just (RenameDialog d) ->
                    ( { model | dialog = Just (RenameDialog { d | text = text, error = Nothing }) }, Cmd.none )

                Just (NewDialog d) ->
                    ( { model | dialog = Just (NewDialog { d | name = text, error = Nothing }) }, Cmd.none )

                _ ->
                    ( model, Cmd.none )

        NewKind kind ->
            case model.dialog of
                Just (NewDialog d) ->
                    ( { model | dialog = Just (NewDialog { d | kind = kind, children = [], query = "", suggestions = [], next = Nothing, itemsAre = AllOf, primitive = Nothing, error = Nothing }) }, Cmd.none )
                        |> andThen (newSuggestions "")

                _ ->
                    ( model, Cmd.none )

        NewItemsAre relation ->
            case model.dialog of
                Just (NewDialog d) ->
                    ( { model
                        | dialog =
                            Just
                                (NewDialog
                                    { d | itemsAre = relation }
                                )
                      }
                    , Cmd.none
                    )

                _ ->
                    ( model, Cmd.none )

        NewPrimitive prop ->
            case model.dialog of
                Just (NewDialog d) ->
                    ( { model | dialog = Just (NewDialog { d | primitive = Just prop, error = Nothing }) }, Cmd.none )

                _ ->
                    ( model, Cmd.none )

        NewQuery text ->
            case model.dialog of
                Just (NewDialog d) ->
                    ( { model | dialog = Just (NewDialog { d | query = text }) }, Cmd.none ) |> andThen (newSuggestions text)

                _ ->
                    ( model, Cmd.none )

        NewAddChild name ->
            case model.dialog of
                Just (NewDialog d) ->
                    ( { model
                        | dialog =
                            Just
                                (NewDialog
                                    { d
                                        | children =
                                            -- a second click on a chosen one takes it out
                                            if List.member name d.children then
                                                List.filter ((/=) name) d.children

                                            else
                                                d.children ++ [ name ]
                                        , error = Nothing
                                    }
                                )
                      }
                    , Cmd.none
                    )

                _ ->
                    ( model, Cmd.none )

        NewRemoveChild name ->
            case model.dialog of
                Just (NewDialog d) ->
                    ( { model | dialog = Just (NewDialog { d | children = List.filter ((/=) name) d.children }) }, Cmd.none )

                _ ->
                    ( model, Cmd.none )

        ConfirmDialog ->
            case model.dialog of
                Just (RenameDialog d) ->
                    if d.text == d.name then
                        ( { model | dialog = Nothing }, Cmd.none )

                    else
                        applyEdit (AfterRename d.text) (Edit.RenameSchema d.name (String.trim d.text)) model

                Just (DeleteDialog d) ->
                    applyEdit AfterDelete (Edit.DeleteSchema d.name) model

                Just (CloseWorkspaceDialog d) ->
                    closeWorkspace d.db { model | dialog = Nothing }

                Just (SignInDialog _) ->
                    update SignIn model

                Just (SaveDialog _) ->
                    update SaveToGitHub model

                Just (PullDialog _) ->
                    update CreatePull model

                Just (ReviewDialog _) ->
                    update SubmitReview model

                Just (MergeDialog _) ->
                    update MergePull model

                Just (NewDialog d) ->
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
                    applyEdit (AfterCreate name)
                        (case firstPrimitive d of
                            Just prop ->
                                Edit.Compound [ create, Edit.UpsertItemTypeProperty name (toProperty (usualPrimitive prop)) ]

                            Nothing ->
                                create
                        )
                        model

                Nothing ->
                    ( model, Cmd.none )

        CloseDialog ->
            ( { model | dialog = Nothing }, Cmd.none )

        ShowChanges show ->
            setParams True (\p -> { p | changes = show, compare = Nothing }) model

        ShowEdits show ->
            ( { model | showEdits = show }, Cmd.none )

        ChooseCompare choice ->
            case choice of
                CompareSource ->
                    setParams True (\p -> { p | compare = Nothing }) { model | compareOther = False, compareError = Nothing }

                CompareWith other ->
                    setParams True (\p -> { p | compare = Just other }) { model | compareOther = False, compareError = Nothing }

                CompareOther ->
                    let
                        f =
                            model.compareForm
                    in
                    -- the fields start on what it is compared with, when that is on GitHub
                    ( { model
                        | compareOther = True
                        , compareError = Nothing
                        , compareForm =
                            case Maybe.andThen .compare (currentParams model) of
                                Just (GitHub g) ->
                                    { f | owner = g.owner, repo = g.repo, ref = g.ref }

                                _ ->
                                    f
                      }
                    , Cmd.none
                    )

        ToggleCompared i ->
            case model.compared of
                Just c ->
                    ( { model
                        | unticked =
                            if List.member i model.unticked then
                                -- ticking an edit ticks the edits it needs
                                List.filter (\j -> not (List.member j (withDependencies c.changes.dependencies i))) model.unticked

                            else
                                -- unticking it unticks the edits that need it
                                Set.toList (Set.fromList (model.unticked ++ withDependents c.changes.dependencies i))
                      }
                    , Cmd.none
                    )

                Nothing ->
                    ( model, Cmd.none )

        BringIn ->
            case ( model.compared, currentDb model ) of
                ( Just c, Just db ) ->
                    send (PApply AfterBringIn)
                        [ ( "tag", E.string "BringIn" )
                        , ( "db", E.string db )
                        , ( "otherDb", E.string (Route.dbName c.with) )
                        , ( "source", bridgeSource c.with )
                        , ( "dropped", E.list E.int model.unticked )
                        , ( "expected", E.int (List.length c.changes.edits) )
                        ]
                        model

                _ ->
                    ( model, Cmd.none )

        AskRevert i ->
            case model.changes of
                Just c ->
                    ( { model | confirmRevert = Just (withDependents c.dependencies i), changesError = Nothing }, Cmd.none )

                Nothing ->
                    ( model, Cmd.none )

        CancelRevert ->
            ( { model | confirmRevert = Nothing }, Cmd.none )

        ConfirmRevert ->
            case ( model.confirmRevert, model.changes, currentDb model ) of
                ( Just indexes, Just c, Just db ) ->
                    send (PApply AfterRevert)
                        [ ( "tag", E.string "Revert" )
                        , ( "db", E.string db )
                        , ( "indexes", E.list E.int indexes )
                        , ( "expected", E.int (List.length c.edits) )
                        ]
                        model

                _ ->
                    ( model, Cmd.none )

        CopyLog log ->
            send (PDeliver "log") [ ( "tag", E.string "Copy" ), ( "text", E.string (changeLogMarkdown log) ) ] model


history : String -> Model -> ( Model, Cmd Msg )
history tag model =
    case currentDb model of
        Just db ->
            send (PApply AfterPlain) [ ( "tag", E.string tag ), ( "db", E.string db ) ] model

        Nothing ->
            ( model, Cmd.none )


openDialog : (T.Header -> Dialog) -> Model -> ( Model, Cmd Msg )
openDialog make model =
    case ( model.detail.header, currentDb model ) of
        ( Just header, Just db ) ->
            query PDialogUsers db T.usersSql [ E.string header.name ] { model | dialog = Just (make header) }

        _ ->
            ( model, Cmd.none )


newSuggestions : String -> Model -> ( Model, Cmd Msg )
newSuggestions text model =
    case model.dialog of
        Just (NewDialog d) ->
            case newRelation d of
                Just relation ->
                    suggest ForNew d.kind relation "" text model

                Nothing ->
                    ( model, Cmd.none )

        _ ->
            ( model, Cmd.none )


{-| A free-entry enumeration constant's const, typed as its primitive is -}
parseConst : String -> String -> Result String E.Value
parseConst jsonType text =
    if text == "" then
        Err "Enter a value."

    else
        case jsonType of
            "number" ->
                String.toFloat text |> Maybe.map E.float |> Result.fromMaybe "Enter a number."

            "integer" ->
                String.toInt text |> Maybe.map E.int |> Result.fromMaybe "Enter a whole number."

            "boolean" ->
                case text of
                    "true" ->
                        Ok (E.bool True)

                    "false" ->
                        Ok (E.bool False)

                    _ ->
                        Err "Enter true or false."

            _ ->
                Ok (E.string text)


constValue : String -> E.Value
constValue c =
    D.decodeString D.value c |> Result.withDefault (E.string c)


{-| The value a field shows when no draft is open, and the edit that sets it to the text -}
fieldEdit : Model -> Field -> String -> Maybe ( String, Edit )
fieldEdit model field text =
    let
        ownEnumConst name f c =
            model.detail.enumConsts |> List.filter (\o -> o.source == name && o.field == f && o.const == c) |> List.head
    in
    model.detail.header
        |> Maybe.andThen
            (\h ->
                case field of
                    FDescription ->
                        Just ( h.description, Edit.SetDescription h.name text )

                    FUsageTips ->
                        Just ( h.usageTips, Edit.SetUsageTips h.name text )

                    FEnumConstTitle f c ->
                        ownEnumConst h.name f c
                            |> Maybe.map (\o -> ( o.title, Edit.UpsertEnumConst h.name { field = f, const = constValue c, title = text, description = o.description } ))

                    FEnumConstDescription f c ->
                        ownEnumConst h.name f c
                            |> Maybe.map (\o -> ( o.description, Edit.UpsertEnumConst h.name { field = f, const = constValue c, title = o.title, description = text } ))

                    FPattern prop ->
                        ownPrimitive model h.name prop
                            |> Maybe.map
                                (\p ->
                                    let
                                        pattern =
                                            String.trim text
                                    in
                                    ( Maybe.withDefault "" p.pattern
                                    , Edit.UpsertItemTypeProperty h.name
                                        (toProperty
                                            (if pattern == "" then
                                                { p | pattern = Nothing }

                                             else
                                                { p | pattern = Just pattern, format = Nothing }
                                            )
                                        )
                                    )
                                )

                    _ ->
                        Nothing
            )


ownPrimitive : Model -> String -> String -> Maybe T.Primitive
ownPrimitive model name prop =
    model.detail.primitives |> List.filter (\p -> p.source == name && p.prop == prop) |> List.head


toProperty : T.Primitive -> Edit.Property
toProperty p =
    { prop = p.prop, jsonType = p.jsonType, isArray = p.isArray, format = p.format, pattern = p.pattern, uniqueItems = p.uniqueItems, required = p.required }


fieldValue : Model -> Field -> String
fieldValue model field =
    case Dict.get (fieldKey field) model.drafts of
        Just d ->
            d.text

        Nothing ->
            fieldEdit model field "" |> Maybe.map Tuple.first |> Maybe.withDefault ""


takeWhile : (a -> Bool) -> List a -> List a
takeWhile keep xs =
    case xs of
        x :: rest ->
            if keep x then
                x :: takeWhile keep rest

            else
                []

        [] ->
            []


capitalize : String -> String
capitalize s =
    String.toUpper (String.left 1 s) ++ String.dropLeft 1 s


{-| Where a rejected edit's reason shows: under its field, in its dialog or picker, or at
the top. Nothing was applied, so there is nothing to undo. -}
rejected : After -> String -> Model -> Model
rejected after err model =
    let
        withDialogError d =
            case d of
                RenameDialog r ->
                    RenameDialog { r | error = Just err }

                DeleteDialog r ->
                    DeleteDialog { r | error = Just err }

                NewDialog r ->
                    NewDialog { r | error = Just err }

                CloseWorkspaceDialog r ->
                    CloseWorkspaceDialog r

                SignInDialog r ->
                    SignInDialog { r | error = Just err, checking = False }

                SaveDialog r ->
                    SaveDialog { r | error = Just err, saving = False }

                PullDialog r ->
                    PullDialog { r | error = Just err, opening = False }

                ReviewDialog r ->
                    ReviewDialog { r | error = Just err, sending = False }

                MergeDialog r ->
                    MergeDialog { r | error = Just err, sending = False }
    in
    case after of
        AfterDraft key ->
            { model | drafts = Dict.update key (Maybe.map (\d -> { d | error = Just err })) model.drafts }

        AfterNewEnumConst field ->
            { model
                | drafts =
                    Dict.update (fieldKey (FNewConst field))
                        (\d -> Just { text = Maybe.withDefault "" (Maybe.map .text d), error = Just err })
                        model.drafts
            }

        AfterPicker ->
            { model | picker = Maybe.map (\p -> { p | error = Just err }) model.picker }

        AfterRevert ->
            { model | changesError = Just err }

        AfterBringIn ->
            { model | compareError = Just err }

        AfterConstraint ->
            { model | constraintForm = Maybe.map (\f -> { f | error = Just err }) model.constraintForm }

        AfterPlain ->
            { model | error = Just err }

        _ ->
            case model.dialog of
                Just d ->
                    { model | dialog = Just (withDialogError d) }

                Nothing ->
                    { model | error = Just err }


{-| An edit, undo or redo went in: the workspace's problems and history are current again,
and what is on screen is reloaded -}
applied : After -> D.Value -> Model -> ( Model, Cmd Msg )
applied after value model =
    let
        problems =
            D.decodeValue (D.field "problems" (D.list T.problemDecoder)) value |> Result.withDefault []

        counts =
            D.decodeValue (D.field "history" (D.map2 Tuple.pair (D.field "undo" D.int) (D.field "redo" D.int))) value
                |> Result.withDefault ( 0, 0 )

        updated =
            case currentDb model of
                Just db ->
                    { model
                        | workspaces =
                            Dict.update db
                                (Maybe.map (\ws -> { ws | problems = problemsByName problems, undo = Tuple.first counts, redo = Tuple.second counts }))
                                model.workspaces
                    }

                Nothing ->
                    model

        go change m =
            ( m, Nav.replaceUrl m.key (Route.toString (InWorkspace (currentSource m) (change (currentParamsOr m)))) )
    in
    (case after of
        AfterDraft key ->
            refresh
                { updated
                    | settling =
                        case Dict.get key updated.drafts of
                            Just d ->
                                ( key, d.text ) :: updated.settling

                            Nothing ->
                                updated.settling
                }

        AfterNewEnumConst field ->
            refresh { updated | drafts = List.foldl (\f -> Dict.remove (fieldKey f)) updated.drafts [ FNewConst field, FNewTitle field, FNewDescription field ] }

        AfterRename name ->
            go (\p -> { p | selected = Just name }) { updated | dialog = Nothing } |> andThen refreshList

        AfterDelete ->
            go (\p -> { p | selected = Nothing }) { updated | dialog = Nothing } |> andThen refreshList

        AfterCreate name ->
            ( { updated | dialog = Nothing }
            , Nav.pushUrl updated.key (Route.toString (InWorkspace (currentSource updated) (currentParamsOr updated |> (\p -> { p | selected = Just name, tab = Details }))))
            )
                |> andThen refreshList

        AfterPicker ->
            refresh { updated | picker = Nothing }

        AfterPlain ->
            refresh updated

        AfterRevert ->
            refresh { updated | confirmRevert = Nothing }

        AfterBringIn ->
            refresh { updated | unticked = [], compareError = Nothing }

        AfterConstraint ->
            refresh { updated | constraintForm = Nothing }
    )
        -- the markers and the changed filter follow the changes, and a comparison follows both
        |> andThen requestChanges
        |> andThen requestCompare


refreshList : Model -> ( Model, Cmd Msg )
refreshList model =
    case ( currentDb model, currentParams model ) of
        ( Just db, Just p ) ->
            let
                list =
                    model.list

                compiled =
                    list.compiled
            in
            ( dropPending (\x -> x == PListPage || x == PListCount || x == PListRefresh) model, Cmd.none )
                |> andThen (query PListCount db (T.countSql compiled.where_) compiled.params)
                |> andThen (query PListRefresh db (T.pageSql compiled.where_ (max T.pageSize (List.length list.rows))) (compiled.params ++ [ E.string "" ]))
                |> andThen (reloadListMembers db)

        _ ->
            ( model, Cmd.none )


currentSource : Model -> Source
currentSource model =
    case model.route of
        InWorkspace source _ ->
            source

        _ ->
            Bundled


currentParamsOr : Model -> Params
currentParamsOr model =
    currentParams model |> Maybe.withDefault defaultParams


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


rowsOf : D.Decoder a -> D.Value -> List a
rowsOf decoder value =
    D.decodeValue (D.field "rows" (D.list decoder)) value |> Result.withDefault []


respond : Purpose -> String -> D.Value -> Model -> ( Model, Cmd Msg )
respond purpose tag value model =
    if tag == "Nothing" then
        ( model, Cmd.none )

    else if tag == "Failed" then
        let
            err =
                D.decodeValue (D.field "error" D.string) value |> Result.withDefault "The request failed"
        in
        case purpose of
            POpen db ->
                ( { model | opening = Dict.update db (Maybe.map (\o -> { o | error = Just err })) model.opening }, Cmd.none )

            PListPage ->
                let
                    list =
                        model.list
                in
                ( { model
                    | list =
                        if list.replacing then
                            -- a failed search shows no rows from the one before
                            { list | rows = [], count = Nothing, loading = False, replacing = False, error = Just err }

                        else
                            { list | loading = False, error = Just err }
                  }
                , Cmd.none
                )

            PListCount ->
                let
                    list =
                        model.list
                in
                ( { model | list = { list | error = Just err } }, Cmd.none )

            PExample ->
                let
                    example =
                        model.example
                in
                ( { model | example = { example | error = Just err } }, Cmd.none )

            PDefinition ->
                let
                    definition =
                        model.definition
                in
                ( { model | definition = { definition | error = Just err } }, Cmd.none )

            PApply after ->
                ( rejected after (capitalize err) model, Cmd.none )

            PChanges ->
                ( { model | changesError = Just err }, Cmd.none )

            PCompare _ _ ->
                ( { model | compareError = Just err }, Cmd.none )

            PForks ->
                -- suggestions are a help: without them the fields still take any text
                ( { model | forks = Just [] }, Cmd.none )

            PRefs key ->
                ( { model | refs = Dict.insert key { branches = [], tags = [] } model.refs }, Cmd.none )

            PSignIn ->
                case model.dialog of
                    Just (SignInDialog d) ->
                        ( { model | dialog = Just (SignInDialog { d | checking = False, error = Just err }) }, Cmd.none )

                    _ ->
                        ( { model | error = Just err }, Cmd.none )

            PSave ->
                case model.dialog of
                    Just (SaveDialog d) ->
                        ( { model | dialog = Just (SaveDialog { d | saving = False, error = Just err }) }, Cmd.none )

                    _ ->
                        ( { model | error = Just ("Could not save to GitHub: " ++ err) }, Cmd.none )

            POpenPull ->
                case model.dialog of
                    Just (PullDialog d) ->
                        ( { model | dialog = Just (PullDialog { d | opening = False, error = Just err }) }, Cmd.none )

                    _ ->
                        ( { model | error = Just ("Could not open the pull request: " ++ err) }, Cmd.none )

            PPullAction ->
                case model.dialog of
                    Just (ReviewDialog d) ->
                        ( { model | dialog = Just (ReviewDialog { d | sending = False, error = Just err }) }, Cmd.none )

                    Just (MergeDialog d) ->
                        ( { model | dialog = Just (MergeDialog { d | sending = False, error = Just err }) }, Cmd.none )

                    _ ->
                        ( { model | error = Just err }, Cmd.none )

            PPulls ->
                ( { model | pulls = Just (Err err) }, Cmd.none )

            PRename ->
                ( { model | error = Just err }, Cmd.none )

            _ ->
                ( { model | status = Nothing, error = Just err }, Cmd.none )

    else
        case purpose of
            POpen db ->
                let
                    problems =
                        D.decodeValue (D.field "problems" (D.list T.problemDecoder)) value |> Result.withDefault []

                    open o =
                        { model
                            | opening = Dict.remove db model.opening
                            , workspaces =
                                Dict.insert db
                                    { source = o.source
                                    , title = o.title
                                    , problems = problemsByName problems
                                    , undo = 0
                                    , redo = 0
                                    , changed = []
                                    , changeCount = 0
                                    , unsaved = 0
                                    , origin =
                                        D.decodeValue (D.map2 (\c f -> { commit = c, path = f }) (D.field "commit" D.string) (D.field "path" D.string)) value
                                            |> Result.toMaybe
                                    , branch =
                                        D.decodeValue (D.field "branch" (D.map2 (\r b -> { repo = r, branch = b }) (D.field "repo" D.string) (D.field "branch" D.string))) value
                                            |> Result.toMaybe
                                    , pull = D.decodeValue (D.field "pull" pullInfoDecoder) value |> Result.toMaybe
                                    , baseUnreadable = D.decodeValue (D.field "baseUnreadable" D.bool) value |> Result.withDefault False
                                    }
                                    model.workspaces
                        }
                in
                case Dict.get db model.opening of
                    Just o ->
                        if currentDb model == Just db then
                            sync Nothing (open o)

                        else
                            -- another tab is on screen, and stays there; this one loads its
                            -- views when it is shown
                            ( open o, Cmd.none )

                    Nothing ->
                        ( model, Cmd.none )

            PListCount ->
                let
                    list =
                        model.list
                in
                ( { model | list = { list | count = rowsOf (D.field "n" D.int) value |> List.head } }, Cmd.none )

            PSummary ->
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
                case currentDb model of
                    Just db ->
                        ( { model
                            | summary =
                                Just
                                    { db = db
                                    , kinds = Dict.fromList (List.map (\( n, k, _ ) -> ( n, k )) rows)
                                    , deprecated = List.length (List.filter (\( _, _, d ) -> d /= 0) rows)
                                    }
                          }
                        , Cmd.none
                        )

                    Nothing ->
                        ( model, Cmd.none )

            PListPage ->
                let
                    list =
                        model.list

                    page =
                        rowsOf T.listRowDecoder value
                in
                if list.replacing then
                    ( { model | list = { list | rows = page, loading = False, replacing = False } }
                    , Task.attempt (\_ -> Ignored) (Dom.setViewportOf "schema-list" 0 0)
                    )

                else
                    ( { model | list = { list | rows = list.rows ++ page, loading = False } }, Cmd.none )

            PListRefresh ->
                let
                    list =
                        model.list
                in
                ( { model | list = { list | rows = rowsOf T.listRowDecoder value, loading = False } }, Cmd.none )

            PApply after ->
                applied after value model

            PCompare db other ->
                let
                    edits =
                        D.decodeValue (D.field "edits" (D.list D.value)) value |> Result.withDefault []

                    same =
                        case model.compared of
                            Just c ->
                                c.db == db && c.with == other && List.map (E.encode 0) c.changes.edits == List.map (E.encode 0) edits

                            Nothing ->
                                False
                in
                ( { model
                    | compared =
                        Just
                            { db = db
                            , with = other
                            , changes =
                                { edits = edits
                                , dependencies = D.decodeValue (D.field "dependencies" (D.list (D.list D.int))) value |> Result.withDefault []
                                , log = D.decodeValue (D.field "log" (D.list D.string)) value |> Result.withDefault []
                                }
                            }
                    , compareError = Nothing

                    -- what is unticked keeps only while the list stays the same
                    , unticked =
                        if same then
                            model.unticked

                        else
                            []
                  }
                , Cmd.none
                )

            PChanges ->
                let
                    edits =
                        D.decodeValue (D.field "edits" (D.list D.value)) value |> Result.withDefault []

                    changes =
                        { edits = edits
                        , dependencies = D.decodeValue (D.field "dependencies" (D.list (D.list D.int))) value |> Result.withDefault []
                        , log = D.decodeValue (D.field "log" (D.list D.string)) value |> Result.withDefault []
                        }

                    changed =
                        D.decodeValue (D.field "changed" (D.list D.string)) value |> Result.withDefault []

                    unsaved =
                        D.decodeValue (D.field "unsaved" D.int) value |> Result.withDefault (List.length edits)

                    updated =
                        case currentDb model of
                            Just db ->
                                { model
                                    | workspaces =
                                        Dict.update db (Maybe.map (\ws -> { ws | changed = changed, changeCount = List.length edits, unsaved = unsaved })) model.workspaces
                                }

                            Nothing ->
                                model
                in
                ( { updated | changes = Just changes, changesError = Nothing }, Cmd.none )
                    |> andThen
                        (\m ->
                            if List.member Search.Changed (Search.parse (currentParamsOr m).q) then
                                refreshList m

                            else
                                ( m, Cmd.none )
                        )

            PSuggestMore for ->
                suggestionsArrived for True value model

            PSuggest (ForSearch prefix) ->
                let
                    found =
                        rowsOf (D.map2 Tuple.pair (D.field "name" D.string) (D.field "kind" D.string)) value
                in
                ( { model | completions = List.map (\( n, k ) -> ( prefix ++ n, kindLabel k )) found, completionIndex = 0 }, Cmd.none )

            PSuggest for ->
                suggestionsArrived for False value model

            PClose ->
                ( model, Cmd.none )

            PSignOut ->
                ( model, Cmd.none )

            PForks ->
                ( { model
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
                , Cmd.none
                )

            PRefs key ->
                ( { model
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
                            model.refs
                  }
                , Cmd.none
                )

            PSignIn ->
                let
                    user =
                        D.decodeValue (D.map2 (\l n -> { login = l, name = n }) (D.field "login" D.string) (D.field "name" D.string)) value
                            |> Result.toMaybe

                    next =
                        case model.dialog of
                            Just (SignInDialog d) ->
                                d.andThen

                            _ ->
                                Nothing
                in
                -- the pull request bar learns whether one can merge
                refreshPull { model | gitHub = user, dialog = Nothing }
                    |> andThen
                        (\m ->
                            case next of
                                Just msg ->
                                    update msg m

                                Nothing ->
                                    ( m, Cmd.none )
                        )

            PSave ->
                case
                    ( D.decodeValue
                        (D.map4 (\r b sha u -> { repo = r, branch = b, sha = sha, url = u })
                            (D.field "repo" D.string)
                            (D.field "branch" D.string)
                            (D.field "sha" D.string)
                            (D.field "url" D.string)
                        )
                        value
                    , currentDb model
                    , currentWorkspace model
                    )
                of
                    ( Ok saved, Just db, Just ws ) ->
                        let
                            -- the workspace is now the branch it was saved on; a pull
                            -- request's stays its pull request when the commit went onto its
                            -- branch
                            onto =
                                case model.dialog of
                                    Just (SaveDialog d) ->
                                        d.onto

                                    _ ->
                                        False

                            source =
                                case ( ws.source, onto ) of
                                    ( Pull _, True ) ->
                                        ws.source

                                    _ ->
                                        case String.split "/" saved.repo of
                                            [ owner, repo ] ->
                                                GitHub { owner = owner, repo = repo, ref = saved.branch }

                                            _ ->
                                                ws.source

                            dialog =
                                case model.dialog of
                                    Just (SaveDialog d) ->
                                        Just (SaveDialog { d | saving = False, saved = Just { repo = saved.repo, branch = saved.branch, url = saved.url } })

                                    other ->
                                        other
                        in
                        ( { model
                            | dialog = dialog
                            , workspaces =
                                Dict.insert db
                                    { ws
                                        | unsaved = 0
                                        , origin = Just { commit = saved.sha, path = "Master-OB-OpenAPI.yaml" }
                                        , branch = Just { repo = saved.repo, branch = saved.branch }
                                        , pull =
                                            if onto then
                                                ws.pull

                                            else
                                                Nothing
                                        , baseUnreadable = ws.baseUnreadable && onto
                                    }
                                    model.workspaces
                          }
                        , Cmd.none
                        )
                            |> andThen (moveWorkspace db source)

                    _ ->
                        ( model, Cmd.none )

            POpenPull ->
                case ( D.decodeValue pullInfoDecoder value, currentDb model, currentWorkspace model ) of
                    ( Ok pr, Just db, Just ws ) ->
                        let
                            source =
                                case String.split "/" pr.repo of
                                    [ owner, repo ] ->
                                        Pull { owner = owner, repo = repo, number = pr.number }

                                    _ ->
                                        ws.source
                        in
                        ( { model
                            | dialog = Nothing
                            , workspaces = Dict.insert db { ws | pull = Just pr } model.workspaces
                          }
                        , Cmd.none
                        )
                            |> andThen (moveWorkspace db source)

                    _ ->
                        ( model, Cmd.none )

            PPull db ->
                case D.decodeValue pullInfoDecoder value of
                    Ok pr ->
                        ( { model | workspaces = Dict.update db (Maybe.map (\ws -> { ws | pull = Just pr })) model.workspaces }, Cmd.none )

                    Err _ ->
                        ( model, Cmd.none )

            PPullAction ->
                case ( D.decodeValue pullInfoDecoder value, currentDb model ) of
                    ( Ok pr, Just db ) ->
                        ( { model
                            | dialog = Nothing
                            , workspaces = Dict.update db (Maybe.map (\ws -> { ws | pull = Just pr })) model.workspaces
                          }
                        , Cmd.none
                        )

                    _ ->
                        ( model, Cmd.none )

            PPulls ->
                ( { model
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
                , Cmd.none
                )

            PRename ->
                requestChanges model

            PDialogUsers ->
                let
                    users =
                        Just (rowsOf T.userDecoder value)
                in
                case model.dialog of
                    Just (RenameDialog d) ->
                        ( { model | dialog = Just (RenameDialog { d | users = users }) }, Cmd.none )

                    Just (DeleteDialog d) ->
                        ( { model | dialog = Just (DeleteDialog { d | users = users }) }, Cmd.none )

                    _ ->
                        ( model, Cmd.none )

            PHeader ->
                let
                    detail =
                        model.detail

                    header =
                        rowsOf T.headerDecoder value |> List.head
                in
                ( { model | detail = { detail | header = header, missing = header == Nothing } }, Cmd.none )

            PReferences ->
                let
                    detail =
                        model.detail
                in
                ( { model | detail = { detail | references = rowsOf T.referenceDecoder value } }, Cmd.none )

            PPrimitives ->
                let
                    detail =
                        model.detail
                in
                ( { model | detail = { detail | primitives = rowsOf T.primitiveDecoder value } }, Cmd.none )

            PEnumConsts ->
                let
                    detail =
                        model.detail
                in
                ( { model | detail = { detail | enumConsts = rowsOf T.enumConstDecoder value } }, Cmd.none )

            PListMembers db name ->
                let
                    tree =
                        model.listTree
                in
                if tree.db == db then
                    ( { model | listTree = { tree | members = Dict.insert name (rowsOf T.listRowDecoder value) tree.members } }, Cmd.none )

                else
                    ( model, Cmd.none )

            PUsers name ->
                let
                    usedBy =
                        model.usedBy
                in
                ( { model | usedBy = { usedBy | users = Dict.insert name (rowsOf T.userDecoder value) usedBy.users } }, Cmd.none )

            PExample ->
                let
                    example =
                        model.example

                    path =
                        D.list (D.oneOf [ D.string, D.map String.fromInt D.int ])

                    collapsed =
                        D.decodeValue (D.field "collapsed" (D.list (D.map2 Tuple.pair (D.field "path" path) (D.field "schema" D.string)))) value
                            |> Result.withDefault []
                in
                ( { model
                    | example =
                        { example
                            | value = D.decodeValue (D.field "value" T.jsonDecoder) value |> Result.toMaybe
                            , collapsed = Dict.fromList collapsed
                        }
                  }
                , Cmd.none
                )

            PDefinition ->
                let
                    definition =
                        model.definition

                    lineLink =
                        D.oneOf
                            [ D.map DrillIn (D.field "in" D.string)
                            , D.map GoTo (D.field "ref" D.string)
                            ]

                    codeAndComment =
                        D.map3 DefinitionLine (D.index 0 D.string) (D.index 1 D.string) (D.index 2 (D.nullable lineLink))
                in
                ( { model
                    | definition =
                        { definition
                            | lines = D.decodeValue (D.field "lines" (D.list codeAndComment)) value |> Result.withDefault []
                            , unfolded = Set.empty
                        }
                  }
                , Cmd.none
                )

            PDeliver how ->
                ( { model
                    | status =
                        Just
                            (case how of
                                "definition-copy" ->
                                    "Copied the definition."

                                "definition-download" ->
                                    "Downloaded the definition."

                                "copy" ->
                                    "Copied the whole example."

                                "download" ->
                                    "Downloaded the whole example."

                                "log" ->
                                    "Copied the change log."

                                _ ->
                                    "Exported the taxonomy."
                            )
                  }
                , Cmd.none
                )



-- VIEW


-- Palette
--
-- Every colour the view uses, by name: a few greys from ink to white, one blue for links,
-- and a colour for each meaning (orange the current tab and changes, amber warnings, red
-- problems and removal). scripts/check_scales.mjs refuses a colour written anywhere else
-- (design doc, Visual design).


{-| Text -}
ink : Color
ink =
    rgb255 31 35 40


{-| Text of quieter controls: tabs, the file tabs -}
inkSoft : Color
inkSoft =
    rgb255 60 64 67


{-| Secondary text: labels, counts, kinds -}
grey : Color
grey =
    rgb255 110 113 118


{-| What is there but not to be read first: disabled controls, dashes, separators -}
faint : Color
faint =
    rgb255 163 166 171


{-| Borders that must show: code, a field under the pointer, bars -}
lineStrong : Color
lineStrong =
    rgb255 208 212 217


{-| Rules under headers, borders of buttons and fields -}
line : Color
line =
    rgb255 225 228 232


{-| Rules between rows; the ground of pills and of a button under the pointer -}
hairline : Color
hairline =
    rgb255 241 242 244


{-| The ground of a row under the pointer, and of code -}
wash : Color
wash =
    rgb255 248 249 250


white : Color
white =
    rgb255 255 255 255


clear : Color
clear =
    rgba255 0 0 0 0


{-| Behind a dialog -}
scrim : Color
scrim =
    rgba 0 0 0 0.3


shadow : Color
shadow =
    rgba 0 0 0 0.15


linkBlue : Color
linkBlue =
    rgb255 21 101 192


linkHover : Color
linkHover =
    rgb255 13 71 161


{-| The current tab, and what has changed -}
orange : Color
orange =
    rgb255 222 110 20


orangeTint : Color
orangeTint =
    rgb255 253 236 220


{-| Warnings: the one colour they have -}
amber : Color
amber =
    rgb255 150 110 20


{-| Problems, and what removes -}
red : Color
red =
    rgb255 180 30 30


redTint : Color
redTint =
    rgb255 253 230 230


{-| A pull request's state, as GitHub colours it -}
openGreen : Color
openGreen =
    rgb255 26 127 55


mergedPurple : Color
mergedPurple =
    rgb255 130 80 223


-- Syntax colours, shared by the JSON and YAML views


schemaKeyColor : Color
schemaKeyColor =
    rgb255 21 101 192


primitiveKeyColor : Color
primitiveKeyColor =
    rgb255 120 60 0


keywordColor : Color
keywordColor =
    rgb255 17 99 41


stringColor : Color
stringColor =
    rgb255 10 48 105


literalColor : Color
literalColor =
    rgb255 123 31 162


commentColor : Color
commentColor =
    rgb255 110 119 129


-- End of the palette


kindLabel : String -> String
kindLabel kind =
    if kind == "item_type" then
        "item type"

    else
        kind


relationLabel : String -> String
relationLabel relation =
    case relation of
        "properties" ->
            "Members"

        "allOf" ->
            "All of"

        "oneOf" ->
            "One of"

        "anyOf" ->
            "Any of"

        _ ->
            relation


minHeightZero : Attribute msg
minHeightZero =
    htmlAttribute (Html.Attributes.style "min-height" "0")


{-| The space left below what comes before, in a column, however tall the content: a code box
in it grows down to the bottom of the window at most, then scrolls inside itself -}
restOfHeight : List (Attribute msg)
restOfHeight =
    [ height fill, htmlAttribute (Html.Attributes.style "flex-basis" "0"), minHeightZero ]


view : Model -> Browser.Document Msg
view model =
    { title =
        case currentWorkspace model of
            Just ws ->
                (currentParams model |> Maybe.andThen .selected |> Maybe.map (\s -> s ++ " · ") |> Maybe.withDefault "") ++ ws.title

            Nothing ->
                currentOpening model |> Maybe.map .title |> Maybe.withDefault "Orange Button Taxonomy Editor"
    , body =
        [ -- no focus style of elm-ui's, which shows on a click too: index.html rings keyboard focus only
          layoutWith { options = [ focusStyle { borderColor = Nothing, backgroundColor = Nothing, shadow = Nothing } ] } [ height fill, Font.size 14, Font.family [ Font.typeface "system-ui", Font.sansSerif ], inFront (dialogView model) ]
            (column [ width fill, height fill, minHeightZero ]
                [ topBar model
                , notices model
                , case ( model.route, currentWorkspace model ) of
                    ( InWorkspace _ p, Just ws ) ->
                        workspaceView model ws p

                    ( InWorkspace _ _, Nothing ) ->
                        openingView (currentOpening model)

                    _ ->
                        el [ width fill, height fill, minHeightZero, scrollbarY ] (home model)
                , workspaceTabs model
                ]
            )
        ]
    }


button : List (Attribute Msg) -> Msg -> String -> Element Msg
button attrs msg label =
    Input.button
        ([ paddingXY 12 6, Border.rounded 4, Border.width 1, Border.color line, mouseOver [ Background.color hairline ] ] ++ attrs)
        { onPress = Just msg, label = text label }


{-| The × that takes a pill or chip away: grey, darkening on hover, as every × is (an
element's item types, a workspace tab). The mark says remove; it needs no colour to. -}
closeMark : String -> Msg -> Element Msg
closeMark label msg =
    Input.button [ Font.color grey, mouseOver [ Font.color ink ], htmlAttribute (Html.Attributes.attribute "aria-label" label) ]
        { onPress = Just msg, label = text "×" }


{-| A button without a border, for an action to keep out of the way (Delete beside Rename) -}
quietButton : Color -> Msg -> String -> Element Msg
quietButton color msg label =
    Input.button [ paddingXY 12 6, Border.rounded 4, Font.color color, mouseOver [ Background.color hairline ] ]
        { onPress = Just msg, label = text label }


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
                    [ choice "sugared" "Compact YAML" "The canonical form, as written to GitHub"
                    , choice "core" "Core form YAML" "One shape per kind, as the importer reads it"
                    ]

            else
                none
    in
    row [ below menu ]
        [ Input.button [ paddingXY 12 6, Border.roundEach { topLeft = 4, bottomLeft = 4, topRight = 0, bottomRight = 0 }, Border.width 1, Border.color line, mouseOver [ Background.color hairline ] ]
            { onPress = Just (ExportYaml "sugared"), label = text "Export YAML" }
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


{-| The triangle that opens and closes a list of members, and the Export menu's caret: drawn,
not a font's ▸ ▾, which most system fonts draw small and each a different size. It is filled
with the text colour (currentColor), so Font.color and mouseOver colour it. -}
disclosure : Bool -> Element msg
disclosure open =
    el [ centerY ]
        (html
            (Svg.svg [ SA.width "10", SA.height "10", SA.viewBox "0 0 10 10", Html.Attributes.attribute "aria-hidden" "true" ]
                [ Svg.polygon
                    [ SA.fill "currentColor"
                    , SA.points
                        (if open then
                            "0,2 10,2 5,8"

                         else
                            "2,0 8,5 2,10"
                        )
                    ]
                    []
                ]
            )
        )


topBar : Model -> Element Msg
topBar model =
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
                            [ if ws.undo + ws.redo > 0 then
                                row [ spacing 4 ] [ historyButton Undo "Undo" ws.undo, historyButton Redo "Redo" ws.redo ]

                              else
                                none
                            , if ws.unsaved > 0 then
                                button [] OpenSave "Save to GitHub…"

                              else if ws.pull == Nothing && ws.branch /= Nothing then
                                button [] (OpenPullDialog "Update the taxonomy") "Open a pull request…"

                              else
                                none
                            ]
                        , exportButtons model
                        ]

                    Nothing ->
                        []
               )
            ++ [ case model.gitHub of
                    Just user ->
                        row [ spacing 8 ]
                            [ el [ Font.color grey, htmlAttribute (Html.Attributes.id "signed-in-as") ] (text ("@" ++ user.login))
                            , button [] SignOut "Sign out"
                            ]

                    Nothing ->
                        button [] OpenSignIn "Sign in to GitHub"
               ]
        )


{-| The open workspaces, as tabs along the bottom of the window like a spreadsheet's sheets,
with a + after them to open a file. The bar is the last row of the page's column, so the
views above shrink to make room and nothing is drawn under it. -}
workspaceTabs : Model -> Element Msg
workspaceTabs model =
    let
        open ws =
            { source = ws.source
            , title = ws.title
            , mark =
                if ws.unsaved > 0 then
                    text " ●"

                else
                    none
            }

        notOpen o =
            { source = o.source
            , title = o.title
            , mark =
                if o.error == Nothing then
                    text " …"

                else
                    el [ Font.color red, htmlAttribute (Html.Attributes.title "Could not be opened") ] (text " !")
            }

        tabs =
            Dict.union (Dict.map (\_ -> open) model.workspaces) (Dict.map (\_ -> notOpen) model.opening)
    in
    if Dict.isEmpty tabs then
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
            (List.map (\( db, tab ) -> workspaceTab (currentDb model == Just db) db tab) (Dict.toList tabs)
                ++ [ openFileTab ]
            )


{-| One tab: its title, a mark for unsaved changes, loading or a failure, and its × -}
workspaceTab : Bool -> String -> { source : Source, title : String, mark : Element Msg } -> Element Msg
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
            { url = Route.toString (InWorkspace tab.source defaultParams)
            , label = row [] [ text tab.title, tab.mark ]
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


{-| What a tab shows until its file is open. A file from disk is not tried again: its text
would only fail the same way. -}
openingView : Maybe Opening -> Element Msg
openingView opening =
    column [ width fill, height fill, padding 24, spacing 16 ]
        (case opening of
            Just o ->
                case ( o.error, o.source ) of
                    ( Nothing, _ ) ->
                        [ el [ Font.color grey ] (text ("Importing " ++ o.title ++ "…")) ]

                    ( Just err, Local _ ) ->
                        [ couldNotOpen o.title err, button [] PickFile "Open a file…" ]

                    ( Just err, _ ) ->
                        [ couldNotOpen o.title err, button [] (OpenAgain o.source) "Try again" ]

            Nothing ->
                []
        )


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


historyButton : Msg -> String -> Int -> Element Msg
historyButton msg label n =
    if n == 0 then
        el [ paddingXY 12 6, Border.rounded 4, Border.width 1, Border.color line, Font.color faint ] (text label)

    else
        button [] msg (label ++ " (" ++ String.fromInt n ++ ")")


notices : Model -> Element Msg
notices model =
    column [ width fill ]
        [ case model.error of
            Just err ->
                row [ width fill, paddingXY 16 8, spacing 12, Background.color redTint ]
                    [ clamped 3 [] err, el [ alignTop ] (button [] DismissError "Dismiss") ]

            Nothing ->
                none
        , case ( model.status, model.route ) of
            ( Just status, InWorkspace _ _ ) ->
                el [ paddingXY 16 6, Font.color grey ] (text status)

            _ ->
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


{-| The taxonomy repository's open pull requests, each opened by a click -}
pullsView : Model -> Element Msg
pullsView model =
    let
        ( owner, name ) =
            taxonomyOwnerAndName model
    in
    column [ spacing 8, width fill, paddingEach { top = 12, bottom = 0, left = 0, right = 0 }, htmlAttribute (Html.Attributes.id "open-pulls") ]
        [ el [ Font.size 16, Font.semiBold ] (text ("Pull requests in " ++ model.taxonomyRepo))
        , case model.pulls of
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
                                { url = Route.toString (InWorkspace (Pull { owner = owner, repo = name, number = pr.number }) defaultParams)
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
        , sourceFields model "source" "Open"
        , paragraph [ Font.color grey, Font.size 12 ]
            [ text "Suggestions are the taxonomy repository, its forks and you, when signed in. Paste a link to a GitHub branch into any field to fill all three, or a link to a pull request to open it." ]
        ]


{-| The owner, repository and ref fields of model.sourceForm, with their suggestions, and
the button that opens or compares; ids start with the prefix -}
sourceFields : Model -> String -> String -> Element Msg
sourceFields model prefix action =
    let
        f =
            model.sourceForm

        field which id label w value =
            let
                shown =
                    shownSuggestions model which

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
    wrappedRow [ spacing 12 ]
        [ field OwnerField (prefix ++ "-owner") "Owner" 170 f.owner
        , field RepoField (prefix ++ "-repo") "Repository" 220 f.repo
        , field RefField (prefix ++ "-ref") "Branch, tag or commit" 180 f.ref
        , el [ alignBottom ] (primaryButton OpenGitHubSource action)
        ]


workspaceView : Model -> Workspace -> Params -> Element Msg
workspaceView model ws p =
    column [ width fill, height fill, minHeightZero ]
        [ case ws.pull of
            Just pr ->
                pullBar model ws pr

            Nothing ->
                none
        , row [ width fill, height fill, minHeightZero, clip ]
            [ leftPanel model ws p
            , rightPanel model ws p
            ]
        ]


{-| The branch a save can commit onto: the workspace's, but for a pull request only when the
person signed in opened it. Anyone else's edits go to a branch of their own. -}
commitsOnto : Model -> Workspace -> Maybe { repo : String, branch : String }
commitsOnto model ws =
    case ws.pull of
        Just pr ->
            if Maybe.map .login model.gitHub == Just pr.author then
                ws.branch

            else
                Nothing

        Nothing ->
            ws.branch


{-| A pull request workspace's bar: what it is, where it stands, and reviewing and merging
it (design doc, GitHub integration, Pull requests) -}
pullBar : Model -> Workspace -> PullInfo -> Element Msg
pullBar model ws pr =
    let
        mine =
            Maybe.map .login model.gitHub == Just pr.author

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
            row [ spacing 8 ] [ button [] (OpenReview "APPROVE") "Approve…", button [] (OpenReview "REQUEST_CHANGES") "Request changes…" ]

          else
            none
        , if pr.state == "open" && pr.canMerge && pr.mergeable == Just True && model.gitHub /= Nothing then
            primaryButton OpenMerge "Merge…"

          else
            none
        , button [] RefreshPull "Refresh"
        ]



-- Left panel


{-| Filters as pills before the input; a list of completions under it while a word is
being typed. The keys the list needs are kept from the input; so is Backspace when it
takes back a pill. -}
searchBox : Model -> Element Msg
searchBox model =
    let
        box =
            model.searchBox

        shown =
            visibleCompletions model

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
                 , htmlAttribute (Html.Attributes.attribute "aria-selected" (if i == model.completionIndex then "true" else "false"))
                 , htmlAttribute (Html.Events.preventDefaultOn "mousedown" (D.succeed ( AcceptCompletion chosen, True )))
                 ]
                    ++ (if i == model.completionIndex then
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


leftPanel : Model -> Workspace -> Params -> Element Msg
leftPanel model ws p =
    column
        [ width (px 380)
        , height fill
        , minHeightZero
        , Border.widthEach { right = 1, left = 0, top = 0, bottom = 0 }
        , Border.color line
        ]
        [ column [ width fill, padding 12, spacing 8 ]
            [ searchBox model
            , crumbs model
            , row [ width fill, Font.color grey, Font.size 12 ]
                [ text
                    (case model.list.count of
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
                    (if ws.changeCount > 0 then
                        actionLink grey (ShowChanges True) ("Changes (" ++ String.fromInt ws.changeCount ++ ")")

                     else
                        -- no changes of its own: the view compares it with something else
                        el [ htmlAttribute (Html.Attributes.title "No changes. Compare it with another branch or workspace.") ]
                            (actionLink grey (ShowChanges True) "Compare…")
                    )
                , el [ paddingXY 12 0 ] (actionLink grey OpenNew "+ New schema")
                ]
            , case model.list.error of
                Just err ->
                    paragraph [ Font.color red ] [ text err ]

                Nothing ->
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
            (List.concatMap (listRows model ws p []) model.list.rows
                ++ [ -- not while new rows are about to replace the ones shown
                     if model.list.loading && (List.isEmpty model.list.rows || List.member PListPage (Dict.values model.pending)) && not (model.list.replacing && not (List.isEmpty model.list.rows)) then
                        el [ padding 12, Font.color grey ] (text "Loading…")

                     else
                        none
                   ]
            )
        ]


crumbs : Model -> Element Msg
crumbs model =
    if List.isEmpty model.trail then
        none

    else
        wrappedRow [ spacing 6, Font.size 12 ]
            (List.indexedMap
                (\i c -> el [ pointer, Font.color linkBlue, mouseOver [ Font.color linkHover ], Events.onClick (GoCrumb i) ] (text (c.label ++ " ›")))
                model.trail
            )


{-| A list of one kind says it once, by its heading: a tag on every row would repeat it, so
the row names it on hover (kindTitle) -}
mixedKindTag : List ( String, String ) -> String -> Element msg
mixedKindTag rows kind =
    if List.all (\( _, k ) -> k == kind) rows then
        none

    else
        kindTag kind


{-| A schema's kind where schemas are listed, spelled out: small, grey and after the name,
so the names lead. Every list of schemas shows it so (design doc, Visual design). -}
kindTag : String -> Element msg
kindTag kind =
    el [ Font.size 12, Font.color grey ] (text (kindLabel kind))


kindTitle : String -> Attribute msg
kindTitle kind =
    htmlAttribute (Html.Attributes.title (kindLabel kind))


{-| A row of the list, and under an open object or array the rows of its members, indented
a step for each level. The path is the row's and its open ancestors' names from the top. -}
listRows : Model -> Workspace -> Params -> List String -> T.ListRow -> List (Element Msg)
listRows model ws p parents r =
    let
        path =
            parents ++ [ r.name ]

        tree =
            model.listTree

        expandable =
            r.kind == "object" || r.kind == "array"

        open =
            expandable && Just tree.db == currentDb model && Set.member path tree.open

        members =
            if open then
                case Dict.get r.name tree.members of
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
                        List.concatMap (listRows model ws p path) rows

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
        , if List.member r.name ws.changed then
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


{-| What an object or array name ends with where schemas are listed: {} for an object, [] for
an array, as in JSON -}
kindSuffix : String -> String
kindSuffix kind =
    case kind of
        "object" ->
            "{}"

        "array" ->
            "[]"

        _ ->
            ""


{-| A kind's suffix in grey, a little apart from the name, in the system monospace fonts
(.braces in index.html), whose braces and brackets are full width in every OS -}
suffixHtml : String -> List (Html.Html msg)
suffixHtml suffix =
    if suffix == "" then
        []

    else
        [ Html.span [ Html.Attributes.class "braces", Html.Attributes.style "color" (cssColor grey), Html.Attributes.style "margin-left" "0.2em" ] [ Html.text suffix ] ]


{-| A schema's name with its kind's suffix, the suffix grey -}
nameWithKind : String -> String -> Element msg
nameWithKind name kind =
    case kindSuffix kind of
        "" ->
            text name

        suffix ->
            -- one run of text, so it clips and copies as one name
            html (Html.span [] (Html.span [] [ Html.text name ] :: suffixHtml suffix))



-- Right panel


rightPanel : Model -> Workspace -> Params -> Element Msg
rightPanel model ws p =
    column [ width fill, height fill, minHeightZero, scrollbarY, padding 24, spacing 16 ]
        (if p.changes then
            changesView model ws

         else
         case ( p.selected, model.detail.header ) of
            ( Nothing, _ ) ->
                [ overview model ws ]

            ( Just name, Nothing ) ->
                [ el [ Font.color grey ]
                    (text
                        (if model.detail.missing then
                            "There is no schema named " ++ name ++ "."

                         else
                            "Loading " ++ name ++ "…"
                        )
                    )
                ]

            ( Just _, Just header ) ->
                [ headerView model ws header
                , tabBar model.editing p.tab
                , case p.tab of
                    Details ->
                        details model header

                    UsedBy ->
                        usedByView model header.name

                    Example ->
                        exampleView model header.name

                    OpenApi ->
                        definitionView model
                ]
        )


{-| With no schema chosen, what the file holds and what needs attention: its schemas by kind,
then its warnings and problems by rule and kind. Every number opens the list of those
schemas (design doc, Visual design) -}
overview : Model -> Workspace -> Element Msg
overview model ws =
    let
        all =
            Dict.values ws.problems |> List.concat

        ofSeverity severity =
            List.filter (\x -> x.severity == severity) all

        summary =
            model.summary |> Maybe.andThen (\sm -> if Just sm.db == currentDb model then Just sm else Nothing)

        warnings =
            List.length (ofSeverity "soft")

        problems =
            List.length (ofSeverity "hard")

        counted n one many =
            thousands n ++ " " ++ (if n == 1 then one else many)
    in
    column [ width fill, spacing 32 ]
        [ column [ width fill, spacing 8 ]
            [ el [ Font.size 24, Font.semiBold ] (text ws.title)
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
                    ++ origin ws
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
            ws.changeCount
            [ if ws.changeCount == 0 then
                el [ Font.color grey ] (text "No edits since it was opened.")

              else
                row [ spacing 8 ] [ text ((if ws.changeCount == 1 then "One edit" else thousands ws.changeCount ++ " edits") ++ " since it was opened."), actionLink linkBlue (ShowChanges True) "Show the change log" ]
            ]
        ]


{-| The kinds in the order of the list's tags, each a search -}
overviewKinds : List ( String, String )
overviewKinds =
    [ ( "element", "element" ), ( "item_type", "item type" ), ( "object", "object" ), ( "array", "array" ) ]


kindsTable : Summary -> Element Msg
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
rulesTable : Summary -> String -> Color -> List T.Problem -> Maybe (Element Msg)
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


thousands : Int -> String
thousands n =
    let
        go s =
            if String.length s <= 3 then
                s

            else
                go (String.dropRight 3 s) ++ "," ++ String.right 3 s
    in
    if n < 0 then
        "-" ++ go (String.fromInt (abs n))

    else
        go (String.fromInt n)


origin : Workspace -> List (Element Msg)
origin ws =
        [ case ( ws.source, ws.origin ) of
            ( GitHub g, Just o ) ->
                text (" Opened from " ++ o.path ++ " in " ++ g.owner ++ "/" ++ g.repo ++ " at " ++ g.ref ++ " (" ++ String.left 7 o.commit ++ ").")

            ( Pull g, Just o ) ->
                text
                    (" Opened from "
                        ++ o.path
                        ++ " in "
                        ++ g.owner
                        ++ "/"
                        ++ g.repo
                        ++ " at pull request #"
                        ++ String.fromInt g.number
                        ++ " ("
                        ++ String.left 7 o.commit
                        ++ ")."
                        ++ (if ws.baseUnreadable then
                                " Its base holds no taxonomy the editor reads, so changes are counted from here."

                            else
                                " Changes are counted from where its branch left the base."
                           )
                    )

            _ ->
                none
        ]


headerView : Model -> Workspace -> T.Header -> Element Msg
headerView model ws header =
    column [ width fill, spacing 12 ]
        [ row [ spacing 12, width fill ]
            [ el [ Font.size 24, Font.semiBold ] (text header.name)
            , kindLine model header
            , if header.deprecated then
                deprecatedTag

              else
                none
            , if model.editing then
                row [ alignRight, spacing 12 ]
                    [ Input.checkbox [ Font.size 14 ]
                        { onChange = \b -> ApplyEdit AfterPlain (Edit.SetDeprecated header.name b)
                        , icon = Input.defaultCheckbox
                        , checked = header.deprecated
                        , label = Input.labelRight [] (text "Deprecated")
                        }
                    , button [] OpenRename "Rename…"
                    , quietButton red OpenDelete "Delete…"
                    ]

              else
                none
            ]
        , if model.editing && header.kind == "element" then
            adder model header AllOf "Add an item type"

          else
            none
        , if model.editing then
            -- out by the box's border and padding, so the text stays where it is read
            column [ width fill, spacing 6, moveLeft 7 ]
                [ inPlaceField model "Description" "Add a description" [] FDescription
                , inPlaceField model "Usage tips" "Add usage tips" [] FUsageTips
                ]

          else
            column [ width fill, spacing 12 ]
                [ if header.description == "" then
                    -- the warning, said once, where the description would be
                    el [ Font.color amber ] (text "No description.")

                  else
                    paragraph [] [ text header.description ]
                , if header.usageTips == "" then
                    none

                  else
                    paragraph [ Font.color grey ] [ el [ Font.semiBold ] (text "Usage tips: "), text header.usageTips ]
                ]
        , column [ spacing 4 ]
            (Dict.get header.name ws.problems
                |> Maybe.withDefault []
                -- said where the description would be, or by the empty field's prompt
                |> List.filter (\x -> x.detail /= "has no description")
                |> List.map
                    (\x ->
                        paragraph
                            [ Font.size 12
                            , Font.color
                                (if x.severity == "hard" then
                                    red

                                 else
                                    amber
                                )
                            ]
                            [ text
                                ((if x.severity == "hard" then
                                    "Problem: "

                                  else
                                    "Warning: "
                                 )
                                    ++ x.detail
                                )
                            ]
                    )
            )
        ]


{-| The schema's kind in muted text beside its name; an element's item types follow it, so
they are shown once (design doc, Visual design). Editing, each item type has a remove
button, and the adder under the title row adds one. -}
kindLine : Model -> T.Header -> Element Msg
kindLine model header =
    let
        itemTypes =
            if header.kind == "element" then
                List.filter (\r -> r.relation == "allOf") model.detail.references

            else
                []

        itemType r =
            row [ spacing 2 ]
                [ mutedLink ("in:" ++ header.name) r.name
                , if model.editing then
                    Input.button
                        [ Font.color grey
                        , mouseOver [ Font.color ink ]
                        , paddingXY 4 0
                        , htmlAttribute (Html.Attributes.attribute "aria-label" ("Remove " ++ r.name))
                        , htmlAttribute (Html.Attributes.title ("Remove " ++ r.name))
                        ]
                        { onPress =
                            Just
                                (ApplyEdit AfterPlain
                                    (Edit.RemoveReference { parent = header.name, relation = AllOf, child = r.name })
                                )
                        , label = text "×"
                        }

                  else
                    none
                ]
    in
    row [ Font.size 12, Font.color grey, spacing 6 ]
        (text (kindLabel header.kind)
            :: (if List.isEmpty itemTypes then
                    []

                else
                    text "·" :: List.intersperse (text "+") (List.map itemType itemTypes)
               )
        )


{-| A link that reads as text until hovered: for links that sit in muted lines and in
tables where every cell links -}
mutedLink : String -> String -> Element Msg
mutedLink q name =
    el [ pointer, mouseOver [ Font.color linkBlue ], Events.onClick (Drill q name) ] (text name)


{-| Text wrapped and cut to so many lines, with an ellipsis; the whole text shows on hover -}
clamped : Int -> List (Attribute msg) -> String -> Element msg
clamped lines attrs s =
    el ([ width fill, alignTop, htmlAttribute (Html.Attributes.style "min-width" "0"), htmlAttribute (Html.Attributes.title s) ] ++ attrs)
        (html
            (Html.div
                [ Html.Attributes.style "display" "-webkit-box"
                , Html.Attributes.style "-webkit-line-clamp" (String.fromInt lines)
                , Html.Attributes.style "-webkit-box-orient" "vertical"
                , Html.Attributes.style "overflow" "hidden"
                , Html.Attributes.style "white-space" "normal"
                , Html.Attributes.style "line-height" "1.4"
                ]
                [ Html.text s ]
            )
        )


{-| Text cut to one line with an ellipsis; the whole text shows on hover -}
oneLine : List (Attribute msg) -> String -> Element msg
oneLine attrs s =
    el ([ width fill, htmlAttribute (Html.Attributes.style "min-width" "0"), htmlAttribute (Html.Attributes.title s) ] ++ attrs)
        (html
            (Html.div
                [ Html.Attributes.style "white-space" "nowrap"
                , Html.Attributes.style "overflow" "hidden"
                -- elm-ui's line height is tight, so the clip would cut descenders
                , Html.Attributes.style "line-height" "1.4"
                , Html.Attributes.style "text-overflow" "ellipsis"
                ]
                [ Html.text s ]
            )
        )


deprecatedTag : Element msg
deprecatedTag =
    el [ Font.size 12, paddingXY 6 2, Border.width 1, Border.rounded 4, Border.color grey, Font.color grey ]
        (text "deprecated")


onKey : String -> Msg -> Attribute Msg
onKey key msg =
    htmlAttribute
        (Html.Events.on "keydown"
            (D.field "key" D.string
                |> D.andThen
                    (\k ->
                        if k == key then
                            D.succeed msg

                        else
                            D.fail "another key"
                    )
            )
        )


{-| An input whose edit applies when it loses focus. A rejected edit keeps the text,
outlined, with the reason under it and a Revert button; Escape reverts too. -}
textField : Model -> Bool -> String -> Field -> Element Msg
textField model multiline label field =
    textFieldWith model
        multiline
        (if label == "" then
            Input.labelHidden "value"

         else
            Input.labelAbove [ Font.color grey, Font.size 12 ] (text label)
        )
        Nothing
        []
        field


{-| A field edited where its text is read: no label above it (screen readers have its name)
and a faint box, so Edit mode moves nothing (design doc, Visual design) -}
inPlaceField : Model -> String -> String -> List (Attribute Msg) -> Field -> Element Msg
inPlaceField model label hint attrs =
    textFieldWith model
        True
        (Input.labelHidden label)
        (Just (Input.placeholder [ Font.color grey ] (text hint)))
        ([ paddingXY 6 4, Border.color line, Border.rounded 4, focused [ Border.color linkBlue ] ] ++ attrs)


{-| A table cell edited in place: its text sits where the column's other text does, and its
box shows only on hover or focus, so a table of them still reads as a table (design doc,
Visual design) -}
cellField : Model -> String -> Field -> Element Msg
cellField model label field =
    el [ width fill, moveLeft 7 ]
        (textFieldWith model
            False
            (Input.labelHidden label)
            Nothing
            [ paddingXY 6 4
            , Border.color clear
            , Background.color clear
            , focused [ Border.color linkBlue, Background.color white ]
            , Border.rounded 4
            , mouseOver [ Border.color lineStrong ]
            ]
            field
        )


textFieldWith : Model -> Bool -> Input.Label Msg -> Maybe (Input.Placeholder Msg) -> List (Attribute Msg) -> Field -> Element Msg
textFieldWith model multiline labelEl placeholder extra field =
    let
        err =
            Dict.get (fieldKey field) model.drafts |> Maybe.andThen .error

        attrs =
            [ width fill, paddingXY 8 6, Events.onLoseFocus (CommitDraft field), onKey "Escape" (RevertDraft field) ]
                ++ extra
                ++ (case err of
                        Just _ ->
                            [ Border.color red, Border.width 2 ]

                        Nothing ->
                            []
                   )
    in
    column [ width fill, spacing 4 ]
        [ if multiline then
            Input.multiline attrs { onChange = DraftChanged field, text = fieldValue model field, placeholder = placeholder, label = labelEl, spellcheck = True }

          else
            Input.text attrs { onChange = DraftChanged field, text = fieldValue model field, placeholder = placeholder, label = labelEl }
        , case err of
            Just e ->
                -- Revert first, where it stays in reach however long the reason
                row [ spacing 8, Font.size 12, width fill ] [ el [ alignTop ] (button [] (RevertDraft field) "Revert"), clamped 3 [ Font.color red ] e ]

            Nothing ->
                none
        ]


tabBar : Bool -> Tab -> Element Msg
tabBar editing current =
    row [ spacing 4, width fill, Border.widthEach { bottom = 1, top = 0, left = 0, right = 0 }, Border.color line ]
        (List.map
            (\( tab, label ) ->
                el
                    [ paddingXY 12 8
                    , pointer
                    , Events.onClick (SetTab tab)
                    , Border.widthEach
                        { bottom =
                            if tab == current then
                                2

                            else
                                0
                        , top = 0
                        , left = 0
                        , right = 0
                        }
                    , Border.color orange
                    , if tab == current then
                        Font.semiBold

                      else
                        Font.regular
                    ]
                    (text label)
            )
            [ ( Details, "Details" ), ( UsedBy, "Used by" ), ( Example, "Example" ), ( OpenApi, "OpenAPI" ) ]
            ++ [ el [ alignRight, paddingXY 0 4 ]
                    (button
                        []
                        ToggleEditing
                        (if editing then
                            "Done"

                         else
                            "Edit"
                        )
                    )
               ]
        )


section : String -> List (Element Msg) -> Element Msg
section title body =
    column [ width fill, spacing 8 ] (el [ Font.semiBold, Font.size 16 ] (text title) :: body)


{-| A heading with how many things are under it: the count grey, after the title, as in
"From Device 22", so the title leads (design doc, Visual design) -}
countedHeading : String -> Int -> Element msg
countedHeading title n =
    row
        [ spacing 8
        , Font.size 16
        , htmlAttribute (Html.Attributes.attribute "role" "heading")
        , htmlAttribute (Html.Attributes.attribute "aria-label" (title ++ " " ++ String.fromInt n))
        ]
        [ el [ Font.semiBold ] (text title), el [ Font.color grey ] (text (thousands n)) ]


countedSection : String -> Int -> List (Element Msg) -> Element Msg
countedSection title n body =
    column [ width fill, spacing 8 ] (countedHeading title n :: body)


schemaLink : String -> String -> Element Msg
schemaLink q name =
    el [ pointer, Font.color linkBlue, mouseOver [ Font.color linkHover ], Events.onClick (Drill q name) ] (text name)


firstLine : String -> String
firstLine s =
    let
        l =
            String.lines s |> List.head |> Maybe.withDefault ""
    in
    if String.length l > 140 then
        String.left 140 l ++ "…"

    else
        l


actionLink : Color -> Msg -> String -> Element Msg
actionLink color msg label =
    el [ pointer, Font.size 12, Font.color color, mouseOver [ Font.color linkHover ], Events.onClick msg ] (text label)


{-| An action on one row of a table, shown while the row is hovered where there is hover
(index.html), so a table of Remove links reads as the table it is -}
rowAction : Color -> Msg -> String -> Element Msg
rowAction color msg label =
    el [ htmlAttribute (Html.Attributes.class "row-action") ] (actionLink color msg label)


{-| Remove for a reference of the schema's own; an inherited one is edited on the schema it
comes from -}
referenceAction : T.Header -> T.Reference -> Element Msg
referenceAction header r =
    if r.via == header.name then
        rowAction red
            (ApplyEdit AfterPlain
                (Edit.RemoveReference
                    { parent = header.name
                    , relation = Edit.relationFromString r.relation |> Maybe.withDefault AllOf
                    , child = r.name
                    }
                )
            )
            "Remove"

    else
        -- an inherited one is edited where it comes from, which its "From" heading links to
        none


{-| How an array's items are chosen: one schema, or all, one or any of several. One schema
is offered only while there is at most one. -}
itemsAreChoice : Int -> Relation -> (Relation -> Msg) -> Element Msg
itemsAreChoice count current onChange =
    Input.radioRow [ spacing 16 ]
        { onChange = onChange
        , selected = Just current
        , label = Input.labelAbove [ Font.color grey, Font.size 12, paddingXY 0 4 ] (text "Items are")
        , options =
            [ Input.option AllOf
                (text
                    (if count <= 1 then
                        "one schema"

                     else
                        "all of"
                    )
                )
            , Input.option OneOf (text "one of")
            , Input.option AnyOf (text "any of")
            ]
        }


{-| An object's variants: a value of it is also one (oneOf) or at least one (anyOf) of these
objects, its own and those it inherits. Editing, it gets more of its relation, or switches
between the two; with none of its own, either can start the list. -}
variantsSection : Model -> T.Header -> List T.Reference -> List T.Reference -> (List T.Reference -> Element Msg) -> Element Msg
variantsSection model header own inherited refList =
    let
        ownRelation =
            List.head own |> Maybe.andThen (.relation >> Edit.relationFromString)

        hint relation =
            el [ Font.color grey, Font.size 12 ]
                (text
                    (if relation == "oneOf" then
                        "A value is also exactly one of these objects"

                     else
                        "A value is also at least one of these objects"
                    )
                )

        lists =
            [ "oneOf", "anyOf" ]
                |> List.filterMap
                    (\relation ->
                        case List.filter (\r -> r.relation == relation) (own ++ inherited) of
                            [] ->
                                Nothing

                            rs ->
                                Just (column [ spacing 8 ] [ hint relation, refList (List.sortBy .name rs) ])
                    )

        title =
            case List.map .relation (own ++ inherited) |> List.head of
                Just relation ->
                    "Variants: " ++ String.toLower (relationLabel relation)

                Nothing ->
                    "Variants"
    in
    if List.isEmpty lists && not model.editing then
        none

    else
        section title
            (lists
                ++ (if not model.editing then
                        []

                    else
                        case ownRelation of
                            Just relation ->
                                let
                                    other =
                                        if relation == OneOf then
                                            AnyOf

                                        else
                                            OneOf
                                in
                                [ adder model header relation "Add a variant"
                                , actionLink linkBlue
                                    (ApplyEdit AfterPlain (Edit.SetRelation { parent = header.name, from = relation, to = other }))
                                    ("Make it " ++ String.toLower (relationLabel (Edit.relationToString other)))
                                ]

                            Nothing ->
                                [ adder model header OneOf "Add a variant: one of"
                                , adder model header AnyOf "Add a variant: any of"
                                ]
                   )
            )


{-| Adding a reference: a link that opens a picker offering only allowed kinds -}
adder : Model -> T.Header -> Relation -> String -> Element Msg
adder model header relation label =
    if not model.editing then
        none

    else
        case model.picker of
            Just picker ->
                if picker.relation == relation then
                    pickerView header picker

                else
                    actionLink linkBlue (OpenPicker relation) ("+ " ++ label)

            Nothing ->
                actionLink linkBlue (OpenPicker relation) ("+ " ++ label)


pickerView : T.Header -> Picker -> Element Msg
pickerView header picker =
    column [ spacing 6, width (fill |> maximum 440), padding 12, Border.width 1, Border.color line, Border.rounded 6 ]
        [ Input.text [ paddingXY 8 6, htmlAttribute (Html.Attributes.autofocus True), onKey "Escape" ClosePicker ]
            { onChange = PickerText
            , text = picker.text
            , placeholder = Just (Input.placeholder [] (text "Type part of a name"))
            , label = Input.labelHidden "Schema"
            }
        , column (suggestionBox "picker-options" ForPicker)
            (List.map
                (\( n, k ) ->
                    row
                        [ width fill
                        , spacing 8
                        , paddingXY 4 4
                        , pointer
                        , mouseOver [ Background.color wash ]
                        , Events.onClick (ApplyEdit AfterPicker (Edit.AddReference { parent = header.name, relation = picker.relation, child = n }))
                        , kindTitle k
                        ]
                        [ text n, mixedKindTag picker.suggestions k ]
                )
                picker.suggestions
            )
        , case picker.error of
            Just e ->
                paragraph [ Font.color red, Font.size 12 ] [ text e ]

            Nothing ->
                none
        , button [] ClosePicker "Cancel"
        ]


{-| A list of suggestions that scrolls inside itself and loads its next page near the end -}
suggestionBox : String -> SuggestFor -> List (Attribute Msg)
suggestionBox id for =
    [ width fill
    -- in CSS: elm-ui gives a column's children flex-basis 0px and min-height: min-content,
    -- which beats any maximum height, so the list would grow to all its rows. Its own
    -- height then, up to the maximum:
    , minHeightZero
    , htmlAttribute (Html.Attributes.style "flex" "0 0 auto")
    , htmlAttribute (Html.Attributes.style "max-height" "280px")
    , htmlAttribute (Html.Attributes.style "overflow-y" "auto")
    , htmlAttribute (Html.Attributes.id id)
    , htmlAttribute
        (Html.Events.on "scroll"
            (D.map3 Scroll
                (D.at [ "target", "scrollTop" ] D.float)
                (D.at [ "target", "scrollHeight" ] D.float)
                (D.at [ "target", "clientHeight" ] D.float)
                |> D.map (SuggestionsScrolled for)
            )
        )
    ]


details : Model -> T.Header -> Element Msg
details model header =
    let
        refs =
            model.detail.references

        own relation =
            List.filter (\r -> r.relation == relation && r.via == header.name) refs

        inherited relation =
            List.filter (\r -> r.relation == relation && r.via /= header.name) refs

        drillQ =
            "in:" ++ header.name

        refList rs =
            column [ spacing 6 ]
                (List.map
                    (\r ->
                        row [ spacing 8 ]
                            [ schemaLink drillQ r.name
                            , kindTag r.kind
                            , if r.via /= header.name then
                                el [ Font.color grey, Font.size 12 ] (text ("through " ++ r.via))

                              else
                                none
                            , if model.editing then
                                referenceAction header r

                              else
                                none
                            ]
                    )
                    rs
                )
    in
    column
        (width fill
            :: spacing 24
            :: (if header.kind == "object" then
                    -- Members takes what is left of the window and scrolls inside it
                    restOfHeight

                else
                    []
               )
        )
        (case header.kind of
            "element" ->
                -- its item types are in the header's kind line
                [ valueCard model header ]

            "item_type" ->
                [ valueCard model header
                , if List.isEmpty (refs |> List.filter (\r -> r.relation == "allOf")) && not model.editing then
                    none

                  else
                    section "Composes" [ refList (own "allOf" ++ inherited "allOf"), adder model header AllOf "Compose an item type" ]
                ]

            "object" ->
                [ let
                    parents =
                        own "allOf" ++ inherited "allOf"

                    shown =
                        parents
                  in
                  if List.isEmpty shown then
                    if model.editing then
                        adder model header AllOf "Inherit from an object"

                    else
                        none

                  else
                    section "All of" [ refList shown, adder model header AllOf "Inherit from an object" ]
                , column [ width fill, spacing 8, htmlAttribute (Html.Attributes.style "flex" "0 1 auto"), minHeightZero ]
                    [ countedHeading "Members" (List.length (own "properties" ++ inherited "properties"))
                    , membersTable model header (adder model header Properties "Add a member") (own "properties" ++ inherited "properties")
                    ]
                , variantsSection model header (own "oneOf" ++ own "anyOf") (inherited "oneOf" ++ inherited "anyOf") refList
                ]

            _ ->
                let
                    used =
                        [ "allOf", "oneOf", "anyOf" ] |> List.filter (\r -> not (List.isEmpty (own r)))

                    addRelation =
                        used |> List.head |> Maybe.andThen Edit.relationFromString |> Maybe.withDefault AllOf

                    count =
                        List.length (own (Edit.relationToString addRelation))
                in
                [ if model.editing then
                    itemsAreChoice count
                        addRelation
                        (\to -> ApplyEdit AfterPlain (Edit.SetRelation { parent = header.name, from = addRelation, to = to }))

                  else
                    none
                , column [ spacing 16 ]
                    (List.map
                        (\relation ->
                            -- one line, as an element's value is: "Array of Device obj"
                            row [ spacing 12, Font.size 16 ]
                                [ el [ Font.semiBold, alignTop ]
                                    (text
                                        (if relation == "allOf" && count <= 1 then
                                            "Array of"

                                         else
                                            "Array of " ++ String.toLower (relationLabel relation)
                                        )
                                    )
                                , el [ alignTop ] (refList (own relation))
                                ]
                        )
                        used
                    )
                , adder model header addRelation "Add"
                ]
        )


{-| An object's members, one line each, its own and those it inherits together: elements,
then objects, then arrays, each by name. The name links and reads as text until hovered,
with {} after an object's and [] after an array's; an inherited member names the object it
comes from in grey. The value says what a document holds there ("string · 11 unit enumeration constants",
"array of Warranty"). In Edit mode its own have a remove action, and the adder is last. -}
membersTable : Model -> T.Header -> Element Msg -> List T.Reference -> Element Msg
membersTable model header addMember members =
    let
        name =
            header.name

        ordered =
            List.sortBy (\r -> ( kindOrder r.kind, r.name )) members

        -- the name gives way to "from …", cut with an ellipsis, whole on hover
        nameCell r =
            el [ width fill, htmlAttribute (Html.Attributes.style "min-width" "0"), htmlAttribute (Html.Attributes.title (r.name ++ kindSuffix r.kind)) ]
                (html
                    (Html.div [ Html.Attributes.style "display" "flex", Html.Attributes.style "gap" "8px", Html.Attributes.style "align-items" "baseline", Html.Attributes.style "line-height" "1.4" ]
                        (Html.span
                            [ Html.Attributes.class "member-ref"
                            , Html.Attributes.style "cursor" "pointer"
                            , Html.Attributes.style "white-space" "nowrap"
                            , Html.Attributes.style "overflow" "hidden"
                            , Html.Attributes.style "text-overflow" "ellipsis"
                            , Html.Attributes.style "min-width" "0"
                            , Html.Events.onClick (Drill ("in:" ++ name) r.name)
                            ]
                            (Html.span [] [ Html.text r.name ]
                                :: (if kindSuffix r.kind == "" then
                                        []

                                    else
                                        suffixHtml (kindSuffix r.kind)
                                   )
                            )
                            :: (if r.via /= name then
                                    [ Html.span [ Html.Attributes.style "flex" "none", Html.Attributes.style "font-size" "12px", Html.Attributes.style "color" (cssColor grey) ]
                                        [ Html.text "from "
                                        , Html.span
                                            [ Html.Attributes.style "cursor" "pointer"
                                            , Html.Attributes.style "color" (cssColor linkBlue)
                                            , Html.Events.onClick (Drill ("in:" ++ name) r.via)
                                            ]
                                            [ Html.text r.via ]
                                        ]
                                    ]

                                else
                                    []
                               )
                        )
                    )
                )

        columns =
            [ RuledColumn (fillPortion 4) "Name" nameCell
            , RuledColumn (fillPortion 3) "Value" (memberValue name)
            , RuledColumn (fillPortion 5) "Description" (\r -> oneLine [ Font.color grey ] (firstLineWhole r.description))
            ]
                ++ (if model.editing then
                        [ RuledColumn (px 110)
                            ""
                            (\r ->
                                if r.via == name then
                                    referenceAction header r

                                else
                                    none
                            )
                        ]

                    else
                        []
                   )
    in
    -- the header stays; the rows scroll under it, so the table fits the window
    column [ width fill, htmlAttribute (Html.Attributes.style "flex" "0 1 auto"), minHeightZero ]
        [ ruledHeader columns
        , column
            [ width fill
            , spacing 8
            , paddingEach { top = 0, bottom = 12, left = 0, right = 0 }
            , htmlAttribute (Html.Attributes.id "members-rows")
            , htmlAttribute (Html.Attributes.style "overflow-y" "auto")
            , htmlAttribute (Html.Attributes.style "flex" "0 1 auto")
            , minHeightZero
            ]
            (if List.isEmpty ordered then
                [ addMember ]

             else
                [ ruledRows columns ordered, addMember ]
            )
        ]


{-| Elements, then objects, then arrays: how members are ordered wherever they are listed -}
kindOrder : String -> Int
kindOrder kind =
    case kind of
        "element" ->
            0

        "object" ->
            1

        "array" ->
            2

        _ ->
            3


{-| A member's value on one line: an element's in ink; the kind words of the others in grey,
with the names of an array's items in ink, opening the item as the member's name opens the
member, so what is ink can be read or followed and what is grey only says the kind -}
memberValue : String -> T.Reference -> Element Msg
memberValue name r =
    if List.isEmpty r.items then
        oneLine
            (if r.kind == "element" then
                []

             else
                [ Font.color grey ]
            )
            r.value

    else
        let
            prefix =
                String.dropRight (String.length (String.join ", " r.items)) r.value

            item i =
                Html.span
                    [ Html.Attributes.class "member-ref"
                    , Html.Attributes.style "cursor" "pointer"
                    , Html.Attributes.style "color" (cssColor ink)
                    , Html.Events.onClick (Drill ("in:" ++ name) i)
                    ]
                    [ Html.text i ]
        in
        el [ width fill, htmlAttribute (Html.Attributes.style "min-width" "0"), htmlAttribute (Html.Attributes.title r.value) ]
            (html
                (Html.div
                    [ Html.Attributes.style "white-space" "nowrap"
                    , Html.Attributes.style "overflow" "hidden"
                    , Html.Attributes.style "line-height" "1.4"
                    , Html.Attributes.style "text-overflow" "ellipsis"
                    , Html.Attributes.style "color" (cssColor grey)
                    ]
                    (Html.text prefix :: List.intersperse (Html.text ", ") (List.map item r.items))
                )
            )


{-| An item type's own enumeration constants of one field, editable in place. When something in its
lineage already enumerates the field, new constants come from the narrowest inherited set,
with their titles and descriptions; only then are they compatible. Otherwise any value of
the field's type can be entered. -}
enumerationEditor : Model -> String -> String -> String -> Element Msg
enumerationEditor model name field jsonType =
    let
        own =
            List.filter (\o -> o.source == name && o.field == field) model.detail.enumConsts

        inherited =
            model.detail.enumConsts
                |> List.filter (\o -> o.source /= name && o.field == field)
                |> T.effectiveEnumerations
                |> List.head
                |> Maybe.map Tuple.second

        ownConsts =
            List.map .const own
    in
    column [ width fill, spacing 12 ]
        [ -- under the primitive's heading and its Format, the table needs no title
          if List.isEmpty own then
            el [ Font.color grey, Font.size 12 ] (text "No constants of its own yet.")

          else
            ruledTable
                [ RuledColumn (px (codeWidth own)) "Constant" (\o -> mono (T.showConst o.const))
                , RuledColumn (fillPortion 2) "Title" (\o -> cellField model "Title" (FEnumConstTitle field o.const))
                , RuledColumn (fillPortion 3) "Description" (\o -> cellField model "Description" (FEnumConstDescription field o.const))
                , RuledColumn (fillPortion 2) "Validation" (enumConstConstraints name field (constrainable model field))
                , RuledColumn (px 70) "" (\o -> rowAction red (ApplyEdit AfterPlain (Edit.RemoveEnumConst name field (constValue o.const))) "Remove")
                ]
                own
        , case model.constraintForm of
            Just form ->
                if form.field == field && List.member form.const ownConsts then
                    constraintFormView model form

                else
                    none

            Nothing ->
                none
        , case inherited of
            Just values ->
                let
                    source =
                        List.head values |> Maybe.map .source |> Maybe.withDefault ""

                    candidates =
                        List.filter (\o -> not (List.member o.const ownConsts)) values
                in
                column [ spacing 6, width fill ]
                    [ el [ Font.color grey, Font.size 12 ] (text ("Add from " ++ source ++ ", the narrowest enumeration it inherits:"))
                    , wrappedRow [ spacing 6 ]
                        (List.map
                            (\o ->
                                button [ Font.size 12, paddingXY 6 4 ]
                                    (ApplyEdit AfterPlain (Edit.UpsertEnumConst name { field = field, const = constValue o.const, title = o.title, description = o.description }))
                                    ("+ " ++ T.showConst o.const)
                            )
                            candidates
                        )
                    ]

            Nothing ->
                row [ spacing 8, width fill ]
                    [ el [ width (fillPortion 1) ] (textField model False ("New " ++ field) (FNewConst field))
                    , el [ width (fillPortion 2) ] (textField model False "Title" (FNewTitle field))
                    , el [ width (fillPortion 3) ] (textField model False "Description" (FNewDescription field))
                    , el [ alignBottom ] (button [] (AddFreeEnumConst field jsonType) "Add")
                    ]
        ]


{-| The primitives an enumeration constant of field may constrain: the item type's others that have no
format or pattern in the lineage, since the rules let only those take one per constant -}
constrainable : Model -> String -> List String
constrainable model field =
    T.primitives model.detail.primitives
        |> List.map Tuple.first
        |> List.filter (\p -> p.prop /= field && p.format == Nothing && p.pattern == Nothing && p.jsonType == "string")
        |> List.map .prop


enumConstConstraints : String -> String -> List String -> T.EnumConst -> Element Msg
enumConstConstraints name field candidates o =
    let
        constrained =
            List.map .prop o.constraints

        free =
            List.filter (\p -> not (List.member p constrained)) candidates
    in
    column [ width fill, spacing 4, centerY, Font.size 12 ]
        (List.map
            (\c ->
                -- a long pattern is cut to the line, whole on hover
                row [ width fill, spacing 6 ]
                    [ monoLine (T.showConstraints [ c ])
                    , actionLink red (ApplyEdit AfterPlain (Edit.RemoveEnumConstProp name field (constValue o.const) c.prop)) "Remove"
                    ]
            )
            o.constraints
            ++ (case free of
                    first :: _ ->
                        [ actionLink linkBlue (OpenConstraint field o.const first) "+ Validation" ]

                    [] ->
                        []
               )
        )


constraintFormView : Model -> ConstraintForm -> Element Msg
constraintFormView model form =
    let
        constrained =
            model.detail.enumConsts
                |> List.filter (\o -> o.field == form.field && o.const == form.const)
                |> List.concatMap (.constraints >> List.map .prop)

        candidates =
            constrainable model form.field |> List.filter (\p -> not (List.member p constrained))
    in
    column [ width fill, spacing 12, padding 12, Border.width 1, Border.color line, Border.rounded 6, htmlAttribute (Html.Attributes.attribute "aria-label" "New validation") ]
        [ paragraph [ Font.size 14 ] [ text ("When " ++ form.field ++ " is " ++ T.showConst form.const ++ ", require") ]
        , smallRadio "Primitive" form.prop (List.map (\p -> ( p, p )) candidates) (\p -> ConstraintFormChanged { form | prop = p })
        , smallRadio "Validation" (Maybe.withDefault "" form.format) formatChoices (\f -> ConstraintFormChanged { form | format = nonEmpty f })
        , if form.format == Nothing then
            Input.text [ paddingXY 8 6, Font.family [ Font.monospace ], onKey "Enter" SubmitConstraint ]
                { onChange = \t -> ConstraintFormChanged { form | pattern = t }
                , text = form.pattern
                , placeholder = Nothing
                , label = Input.labelAbove [ Font.color grey, Font.size 12 ] (text "Pattern")
                }

          else
            none
        , dialogError form.error
        , row [ spacing 8 ] [ button [] CancelConstraint "Cancel", primaryButton SubmitConstraint "Add validation" ]
        ]


formatChoices : List ( String, String )
formatChoices =
    [ ( "", "pattern" ), ( "date", "date" ), ( "date-time", "date-time" ) ]


nonEmpty : String -> Maybe String
nonEmpty t =
    if t == "" then
        Nothing

    else
        Just t


smallRadio : String -> String -> List ( String, String ) -> (String -> Msg) -> Element Msg
smallRadio label selected choices onChange =
    smallRadioWith label selected choices (\_ -> False) onChange


{-| A radio row whose unavailable choices are greyed out: they stay to say what there is -}
smallRadioWith : String -> String -> List ( String, String ) -> (String -> Bool) -> (String -> Msg) -> Element Msg
smallRadioWith label selected choices disabled onChange =
    let
        dot off state =
            el
                [ width (px 13)
                , height (px 13)
                , Border.rounded 6
                , Border.width
                    (if state == Input.Selected then
                        4

                     else
                        1
                    )
                , Border.color
                    (if off then
                        faint

                     else if state == Input.Selected then
                        linkBlue

                     else
                        grey
                    )
                , Background.color white
                ]
                none

        option ( v, l ) =
            let
                off =
                    disabled v
            in
            Input.optionWith v
                (\state ->
                    row
                        ([ spacing 6 ]
                            ++ (if off then
                                    [ Font.color faint, htmlAttribute (Html.Attributes.style "cursor" "not-allowed") ]

                                else
                                    []
                               )
                        )
                        [ dot off state, text l ]
                )
    in
    Input.radioRow [ spacing 16, Font.size 12 ]
        { onChange = onChange
        , selected = Just selected
        , label = Input.labelLeft [ Font.color grey, Font.size 12, paddingEach { top = 0, right = 12, bottom = 0, left = 0 }, width (px 70) ] (text label)
        , options = List.map option choices
        }


smallCheck : String -> Bool -> (Bool -> Msg) -> Element Msg
smallCheck label checked onChange =
    Input.checkbox [ Font.size 12 ]
        { onChange = onChange, icon = Input.defaultCheckbox, checked = checked, label = Input.labelRight [] (text label) }


primitiveProps : List String
primitiveProps =
    [ "Value", "Unit", "Decimals", "Precision", "StartTime", "EndTime" ]


{-| A new declaration: what the lineage already declares, or the usual shape of the prop -}
newPrimitive : Model -> String -> T.Primitive
newPrimitive model prop =
    case T.primitives model.detail.primitives |> List.map Tuple.first |> List.filter (\p -> p.prop == prop) |> List.head of
        Just p ->
            p

        Nothing ->
            usualPrimitive prop


{-| The usual shape of a primitive nothing in the lineage declares -}
usualPrimitive : String -> T.Primitive
usualPrimitive prop =
    { source = ""
    , prop = prop
    , jsonType =
        if prop == "Decimals" || prop == "Precision" then
            "integer"

        else
            "string"
    , isArray = False
    , format =
        if prop == "StartTime" || prop == "EndTime" then
            Just "date-time"

        else
            Nothing
    , pattern = Nothing
    , required = prop == "Value"
    , uniqueItems = False
    }


{-| An item type's own primitives, editable in place, each with its enumeration constants under it when its
format is enumeration; what it inherits shows in the table above and is edited on the item type it
comes from. An inherited Value or Unit is listed too, saying it is declared here before it is
given an enumeration here or its enumeration is narrowed. -}
primitiveEditor : Model -> String -> Element Msg
primitiveEditor model name =
    let
        own =
            List.filter (\p -> p.source == name) model.detail.primitives

        missing =
            List.filter (\prop -> not (List.member prop (List.map .prop own))) primitiveProps

        inheritedEnumerable =
            T.primitives model.detail.primitives
                |> List.map Tuple.first
                |> List.filter (\p -> enumerable p.prop && not (List.member p.prop (List.map .prop own)))

        heading p note =
            row [ width fill, spacing 12 ]
                [ el [ Font.semiBold ] (text p.prop)
                , note
                ]

        others p =
            List.filter (\d -> d.prop == p.prop && d.source /= name) model.detail.primitives

        names ds =
            List.intersperse (text " and ") (List.map (\d -> schemaLink ("in:" ++ name) d.source) ds)

        primRow p =
            let
                set q =
                    SetPrimitive (toProperty q)

                requiredElsewhere =
                    List.filter .required (others p)
            in
            column [ width fill, spacing 8, paddingXY 0 12, Border.widthEach { top = 1, right = 0, bottom = 0, left = 0 }, Border.color line ]
                [ heading p
                    (row [ width fill, spacing 4 ]
                        [ if List.isEmpty (others p) then
                            none

                          else
                            row [ Font.color grey, Font.size 12, spacing 4 ] (text "also declared by" :: names (others p))
                        , el [ alignRight ] (actionLink red (ApplyEdit AfterPlain (Edit.RemoveItemTypeProperty name p.prop)) ("Remove " ++ p.prop))
                        ]
                    )
                , smallRadio "Type"
                    p.jsonType
                    (List.map (\t -> ( t, t )) [ "string", "number", "integer", "boolean" ])
                    (\t ->
                        if t == "string" then
                            set { p | jsonType = t }

                        else
                            set { p | jsonType = t, format = Nothing, pattern = Nothing }
                    )
                , row [ spacing 16 ]
                    [ el [ width (px 70) ] none
                    , smallCheck "Array" p.isArray (\b -> set { p | isArray = b, uniqueItems = b && p.uniqueItems })
                    , if p.isArray then
                        smallCheck "Unique items" p.uniqueItems (\b -> set { p | uniqueItems = b })

                      else
                        none
                    , smallCheck "Required" p.required (\b -> set { p | required = b })
                    , if p.required || List.isEmpty requiredElsewhere then
                        none

                      else
                        row [ Font.color grey, Font.size 12, spacing 4 ] (text "required anyway by" :: names requiredElsewhere)
                    ]
                , formatEditor model name p
                ]

        inheritedRow p =
            column [ width fill, spacing 8, paddingXY 0 12, Border.widthEach { top = 1, right = 0, bottom = 0, left = 0 }, Border.color line ]
                [ heading p (row [ Font.color grey, Font.size 12, spacing 4 ] [ text "from", schemaLink ("in:" ++ name) p.source ])
                , el [ Font.color grey, Font.size 12 ]
                    (text
                        ("Declare "
                            ++ p.prop
                            ++ (if hasEnumeration model p.prop then
                                    " here to narrow its enumeration."

                                else
                                    " here to give it an enumeration."
                               )
                        )
                    )
                ]
    in
    column [ width fill, spacing 6 ]
        [ countedHeading "Own primitives" (List.length own)
        , if List.isEmpty own then
            el [ Font.color grey, Font.size 12 ] (text "None of its own; everything above comes from the item types it composes.")

          else
            column [ width fill ] (List.map primRow own)
        , if List.isEmpty missing then
            none

          else
            wrappedRow [ spacing 6, paddingXY 0 4 ]
                (el [ Font.color grey, Font.size 12 ] (text "Declare:")
                    :: List.map
                        (\prop -> button [ Font.size 12, paddingXY 6 4 ] (SetPrimitive (toProperty (newPrimitive model prop))) ("+ " ++ prop))
                        missing
                )
        , column [ width fill ] (List.map inheritedRow inheritedEnumerable)
        ]


{-| Whether a primitive with no enumeration constant, format or pattern shows the enumeration format: as chosen
while the item type is open, else for a Unit, since units are almost always a set -}
enumerationByDefault : String -> Model -> Bool
enumerationByDefault prop model =
    Dict.get prop model.enumerationChosen |> Maybe.withDefault (prop == "Unit")


{-| Value and Unit may be enumerated -}
enumerable : String -> Bool
enumerable prop =
    prop == "Value" || prop == "Unit"


hasEnumeration : Model -> String -> Bool
hasEnumeration model prop =
    List.any (\o -> o.field == prop) model.detail.enumConsts


{-| How a primitive's values are limited: a pattern (empty for none), a date or date-time
format, or an enumeration, which is offered as a format too. Enumeration constants, once there are any,
fix the choice until they are removed. -}
formatEditor : Model -> String -> T.Primitive -> Element Msg
formatEditor model name p =
    let
        enumConsts =
            List.filter (\o -> o.field == p.prop) model.detail.enumConsts

        ownEnumConsts =
            List.filter (\o -> o.source == name) enumConsts

        isString =
            p.jsonType == "string"

        selected =
            case p.format of
                Just f ->
                    f

                Nothing ->
                    if enumerable p.prop && (not (List.isEmpty enumConsts) || (p.pattern == Nothing && enumerationByDefault p.prop model)) then
                        "enumeration"

                    else
                        "pattern"

        choices =
            (if isString then
                [ ( "pattern", "pattern" ), ( "date", "date" ), ( "date-time", "date-time" ) ]

             else
                [ ( "pattern", "any" ) ]
            )
                ++ (if enumerable p.prop then
                        [ ( "enumeration", "enumeration" ) ]

                    else
                        []
                   )

        choose f =
            if not (List.isEmpty enumConsts) && f /= "enumeration" then
                -- enumeration constants fix the format until they are removed
                ChooseFormat p.prop True Nothing

            else
                case f of
                    "enumeration" ->
                        ChooseFormat p.prop
                            True
                            (if p.format /= Nothing || p.pattern /= Nothing then
                                Just (toProperty { p | format = Nothing, pattern = Nothing })

                             else
                                Nothing
                            )

                    "pattern" ->
                        ChooseFormat p.prop
                            False
                            (if p.format /= Nothing then
                                Just (toProperty { p | format = Nothing })

                             else
                                Nothing
                            )

                    _ ->
                        ChooseFormat p.prop False (Just (toProperty { p | format = Just f, pattern = Nothing }))
    in
    if List.length choices <= 1 then
        none

    else
        column [ width fill, spacing 8 ]
            [ -- enumeration constants fix the format until they are removed
              smallRadioWith "Validation" selected choices (\f -> f /= "enumeration" && not (List.isEmpty enumConsts)) choose
            , if selected == "pattern" && isString then
                el [ width (fill |> maximum 480) ] (textField model False ("Pattern of " ++ p.prop ++ " (empty for none)") (FPattern p.prop))

              else
                none
            , if selected == "enumeration" then
                column [ width fill, spacing 6 ]
                    [ if not (List.isEmpty ownEnumConsts) then
                        el [ Font.color grey, Font.size 12 ] (text "Remove its constants to choose another validation.")

                      else if not (List.isEmpty enumConsts) then
                        el [ Font.color grey, Font.size 12 ] (text "Its enumeration comes from the item types it composes, so the validation stays enumeration.")

                      else
                        none
                    , enumerationEditor model name p.prop p.jsonType
                    ]

              else
                none
            ]


dialogView : Model -> Element Msg
dialogView model =
    case model.dialog of
        Nothing ->
            none

        Just dialog ->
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
                    (dialogBody model dialog)
                )


usersSummary : String -> Maybe (List T.User) -> String -> Element Msg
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


dialogError : Maybe String -> Element Msg
dialogError err =
    case err of
        Just e ->
            paragraph [ Font.color red ] [ text e ]

        Nothing ->
            none


primaryButton : Msg -> String -> Element Msg
primaryButton =
    button [ Background.color ink, Font.color white, Border.color ink, mouseOver [ Background.color inkSoft ] ]


dialogBody : Model -> Dialog -> List (Element Msg)
dialogBody model dialog =
    case dialog of
        RenameDialog d ->
            [ el [ Font.size 16, Font.semiBold ] (text ("Rename " ++ d.name))
            , Input.text [ paddingXY 8 6, htmlAttribute (Html.Attributes.autofocus True), onKey "Enter" ConfirmDialog ]
                { onChange = DialogText, text = d.text, placeholder = Nothing, label = Input.labelAbove [ Font.color grey, Font.size 12 ] (text "New name") }
            , usersSummary d.name d.users "they will refer to the new name."
            , case model.detail.header of
                Just h ->
                    if h.kind == "item_type" then
                        none

                    else
                        paragraph [ Font.size 12, Font.color amber ]
                            [ text "Property names equal schema names, so every document that uses this one as a key must change too: a breaking change." ]

                Nothing ->
                    none
            , dialogError d.error
            , row [ spacing 8, alignRight ] [ button [] CloseDialog "Cancel", primaryButton ConfirmDialog "Rename" ]
            ]

        DeleteDialog d ->
            [ el [ Font.size 16, Font.semiBold ] (text ("Delete " ++ d.name ++ "?"))
            , usersSummary d.name d.users "their references to it are removed too."
            , paragraph [ Font.color grey, Font.size 12 ] [ text "Undo brings it back with its references." ]
            , dialogError d.error
            , row [ spacing 8, alignRight ] [ button [] CloseDialog "Cancel", button [ Background.color red, Font.color white, Border.color red ] ConfirmDialog "Delete" ]
            ]

        SignInDialog d ->
            [ el [ Font.size 16, Font.semiBold ] (text "Sign in to GitHub")
            , paragraph []
                [ text "Paste a personal access token. The editor keeps it in this browser tab's memory only: it is gone when the page reloads or you sign out." ]
            , paragraph [ Font.color grey, Font.size 12 ]
                [ text ("A fine-grained token needs access to " ++ model.taxonomyRepo ++ ", or to your fork of it, with Contents and Pull requests set to Read and write. A classic token needs the public_repo scope. ")
                , newTabLink [ Font.color linkBlue ] { url = "https://github.com/settings/personal-access-tokens/new", label = text "Create a token on GitHub" }
                ]
            , Input.currentPassword [ paddingXY 8 6, htmlAttribute (Html.Attributes.autofocus True), htmlAttribute (Html.Attributes.id "github-token"), onKey "Enter" SignIn ]
                { onChange = SetToken, text = d.token, placeholder = Just (Input.placeholder [] (text "github_pat_…")), label = Input.labelAbove [ Font.color grey, Font.size 12 ] (text "Token"), show = False }
            , dialogError d.error
            , row [ spacing 8, alignRight ]
                [ button [] CloseDialog "Cancel"
                , if d.checking then
                    el [ paddingXY 12 6, Font.color grey ] (text "Checking…")

                  else
                    primaryButton SignIn "Sign in"
                ]
            ]

        SaveDialog d ->
            let
                ws =
                    currentWorkspace model
            in
            case d.saved of
                Just saved ->
                    [ el [ Font.size 16, Font.semiBold ] (text "Saved to GitHub")
                    , paragraph []
                        [ text "Committed to "
                        , newTabLink [ Font.color linkBlue, htmlAttribute (Html.Attributes.id "saved-branch-link") ] { url = saved.url, label = text saved.branch }
                        , text (" in " ++ saved.repo ++ ".")
                        , case Maybe.andThen .pull ws of
                            Just pr ->
                                text (" Pull request #" ++ String.fromInt pr.number ++ " has the commit.")

                            Nothing ->
                                text " No pull request is open for it yet."
                        ]
                    , row [ spacing 8, alignRight ]
                        (case Maybe.andThen .pull ws of
                            Just _ ->
                                [ primaryButton CloseDialog "Done" ]

                            Nothing ->
                                [ button [] CloseDialog "Done", primaryButton (OpenPullDialog d.message) "Open a pull request…" ]
                        )
                    ]

                Nothing ->
                    let
                        onto =
                            Maybe.andThen (commitsOnto model) ws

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
                                        (", on a new branch in " ++ model.taxonomyRepo ++ " if you can write to it, or else in your fork.")
                                   )
                                ++ (if Maybe.andThen .pull ws /= Nothing then
                                        ""

                                    else
                                        " No pull request is opened; that is a step of its own."
                                   )
                            )
                        ]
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
                    , dialogError d.error
                    , row [ spacing 8, alignRight ]
                        [ button [] CloseDialog "Cancel"
                        , if d.saving then
                            el [ paddingXY 12 6, Font.color grey ] (text "Saving…")

                          else
                            primaryButton SaveToGitHub "Save"
                        ]
                    ]

        PullDialog d ->
            let
                b =
                    currentWorkspace model |> Maybe.andThen .branch
            in
            [ el [ Font.size 16, Font.semiBold ] (text "Open a pull request")
            , paragraph []
                [ text
                    ("A pull request from "
                        ++ (Maybe.map (\x -> x.branch ++ " in " ++ x.repo) b |> Maybe.withDefault "this branch")
                        ++ " into "
                        ++ model.taxonomyRepo
                        ++ "'s default branch. Its description is the change log since the branch left it. Later saves to the branch become part of it."
                    )
                ]
            , Input.text [ paddingXY 8 6, htmlAttribute (Html.Attributes.id "pull-title"), htmlAttribute (Html.Attributes.autofocus True), onKey "Enter" CreatePull ]
                { onChange = SetPullTitle, text = d.title, placeholder = Nothing, label = Input.labelAbove [ Font.color grey, Font.size 12 ] (text "Title") }
            , dialogError d.error
            , row [ spacing 8, alignRight ]
                [ button [] CloseDialog "Cancel"
                , if d.opening then
                    el [ paddingXY 12 6, Font.color grey ] (text "Opening…")

                  else
                    primaryButton CreatePull "Open pull request"
                ]
            ]

        ReviewDialog d ->
            let
                approve =
                    d.event == "APPROVE"
            in
            [ el [ Font.size 16, Font.semiBold ] (text (if approve then "Approve" else "Request changes"))
            , Input.multiline [ height (px 120), htmlAttribute (Html.Attributes.id "review-body"), htmlAttribute (Html.Attributes.autofocus True) ]
                { onChange = SetReviewBody
                , text = d.body
                , placeholder = Nothing
                , label = Input.labelAbove [ Font.color grey, Font.size 12 ] (text (if approve then "Comment (optional)" else "What should change"))
                , spellcheck = True
                }
            , dialogError d.error
            , row [ spacing 8, alignRight ]
                [ button [] CloseDialog "Cancel"
                , if d.sending then
                    el [ paddingXY 12 6, Font.color grey ] (text "Sending…")

                  else
                    primaryButton SubmitReview (if approve then "Approve" else "Request changes")
                ]
            ]

        MergeDialog d ->
            let
                ws =
                    currentWorkspace model
            in
            case Maybe.andThen .pull ws of
                Just pr ->
                    [ el [ Font.size 16, Font.semiBold ] (text ("Merge pull request #" ++ String.fromInt pr.number ++ "?"))
                    , paragraph []
                        [ text
                            ("It merges "
                                ++ (Maybe.andThen .origin ws |> Maybe.map (\o -> String.left 7 o.commit) |> Maybe.withDefault "the head")
                                ++ ", the commit open here, into "
                                ++ pr.baseRef
                                ++ ". If the branch has moved on since, GitHub refuses."
                                ++ (if Maybe.map .unsaved ws |> Maybe.withDefault 0 |> (<) 0 then
                                        " Changes not saved here are not part of it."

                                    else
                                        ""
                                   )
                            )
                        ]
                    , dialogError d.error
                    , row [ spacing 8, alignRight ]
                        [ button [] CloseDialog "Cancel"
                        , if d.sending then
                            el [ paddingXY 12 6, Font.color grey ] (text "Merging…")

                          else
                            primaryButton MergePull "Merge"
                        ]
                    ]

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
                        , column (suggestionBox "new-options" ForNew)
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
                        , options = List.map (\p -> Input.option p (text p)) primitiveProps
                        }
                    ]

              else
                none
            , dialogError d.error
            , row [ spacing 8, alignRight ] [ button [] CloseDialog "Cancel", primaryButton ConfirmDialog "Create" ]
            ]


{-| An element's or item type's value at a glance: its primitives merged over the lineage,
and the enumeration constants in effect -}
valueCard : Model -> T.Header -> Element Msg
valueCard model header =
    let
        name =
            header.name

        prims =
            T.primitives model.detail.primitives

        enumConsts =
            T.effectiveEnumerations model.detail.enumConsts

    in
    column [ width fill, spacing 32 ]
        [ -- the same line in Edit mode: the editor below has each primitive's own part
          valueSummary header model.detail.primitives prims enumConsts
        , if model.editing && header.kind == "item_type" then
            primitiveEditor model name

          else
            column [ width fill, spacing 32 ] (List.map (enumerationTable header) enumConsts)
        ]


{-| The value in one line, a part per primitive: "Value string, required · Unit one of 11
constants". An item type says where a primitive comes from when another item type declares it;
an element's item types are in its header already. -}
valueSummary : T.Header -> List T.Primitive -> List ( T.Primitive, List String ) -> List ( String, List T.EnumConst ) -> Element Msg
valueSummary header declared prims enumConsts =
    let
        links names =
            List.intersperse (el [ Font.color grey ] (text " and ")) (List.map (schemaLink ("in:" ++ header.name)) names)

        part ( p, sources ) =
            let
                enumConstCount =
                    enumConsts |> List.filter (\( f, _ ) -> f == p.prop) |> List.head |> Maybe.map (Tuple.second >> List.length)

                shape =
                    case enumConstCount of
                        Just n ->
                            [ text
                                ((if p.isArray then
                                    "any of "

                                  else
                                    "one of "
                                 )
                                    ++ String.fromInt n
                                    ++ " constants"
                                )
                            ]

                        Nothing ->
                            [ text
                                ((if p.isArray then
                                    "array of "

                                  else
                                    ""
                                 )
                                    ++ Maybe.withDefault p.jsonType p.format
                                )
                            ]
                                ++ (case p.pattern of
                                        Just pat ->
                                            [ text " matching ", el [ Font.family [ Font.monospace ], Font.size 12 ] (text pat) ]

                                        Nothing ->
                                            []
                                   )

                itemType =
                    header.kind == "item_type"

                -- an item type says which item types require it, when it does not itself
                requiredBy =
                    declared |> List.filter (\d -> d.prop == p.prop && d.required) |> List.map .source

                required =
                    if not p.required then
                        []

                    else if itemType && not (List.member header.name requiredBy) then
                        el [ Font.color grey ] (text ", required by ") :: links requiredBy

                    else
                        [ text ", required" ]

                -- and where a primitive it does not declare comes from
                from =
                    if itemType && not (List.member header.name sources) then
                        el [ Font.color grey ] (text " from ") :: links sources

                    else
                        []
            in
            el [ Font.semiBold ] (text p.prop)
                :: text " "
                :: shape
                ++ (if p.uniqueItems then
                        [ text ", unique" ]

                    else
                        []
                   )
                ++ required
                ++ from
    in
    if List.isEmpty prims then
        el [ Font.color grey ] (text "No primitives.")

    else
        paragraph [ Font.size 16, spacing 8 ]
            (prims
                |> List.map part
                |> List.intersperse [ el [ Font.color faint, paddingXY 12 0 ] (text "·") ]
                |> List.concat
            )


{-| An enumeration as a table of one-line rows: code, title, description and what the constant
requires of another primitive. An item type says which item type the set comes from when it
is not its own. -}
enumerationTable : T.Header -> ( String, List T.EnumConst ) -> Element Msg
enumerationTable header ( field, values ) =
    let
        source =
            List.head values |> Maybe.map .source |> Maybe.withDefault ""

        columns =
            [ RuledColumn (px (codeWidth values)) "Constant" (\o -> mono (T.showConst o.const)) ]
                ++ [ RuledColumn (fillPortion 3) "Title" (\o -> oneLine [] o.title) ]
                ++ (if List.any (\o -> o.description /= "") values then
                        [ RuledColumn (fillPortion 5) "Description" (\o -> oneLine [ Font.color grey ] (firstLineWhole o.description)) ]

                    else
                        []
                   )
                ++ (case constrainedProps of
                        [] ->
                            []

                        [ prop ] ->
                            -- one primitive constrained: it names the column, and cells hold only the format or pattern
                            [ RuledColumn (fillPortion 2) prop (\o -> monoLine (List.map constraintText o.constraints |> String.join "; ")) ]

                        _ ->
                            [ RuledColumn (fillPortion 2) "Validation" (\o -> monoLine (T.showConstraints o.constraints)) ]
                   )

        constrainedProps =
            values |> List.concatMap (.constraints >> List.map .prop) |> Set.fromList |> Set.toList

        constraintText c =
            case ( c.format, c.pattern ) of
                ( Just f, _ ) ->
                    "format " ++ f

                ( _, Just pat ) ->
                    "matches " ++ pat

                _ ->
                    ""
    in
    column [ width fill, spacing 12 ]
        [ row [ spacing 8, Font.size 16 ]
            [ el [ Font.semiBold ] (text (field ++ " enumeration"))
            , el [ Font.color grey ] (text (String.fromInt (List.length values)))
            , if header.kind == "item_type" && source /= header.name then
                row [ Font.color grey, Font.size 12, spacing 4 ] [ text "from", schemaLink ("in:" ++ header.name) source ]

              else
                none
            ]
        , ruledTable columns values
        ]


firstLineWhole : String -> String
firstLineWhole s =
    String.lines s |> List.head |> Maybe.withDefault ""


type alias RuledColumn a =
    { width : Length
    , label : String
    , view : a -> Element Msg
    }


{-| A table of rows ruled by hairlines, with no box: the header in small grey over a hairline, then
a row per item. Flex rows rather than elm-ui's table, whose grid tracks do not shrink, so a
cell's one-line text can end in an ellipsis. -}
ruledTable : List (RuledColumn a) -> List a -> Element Msg
ruledTable columns rows =
    column [ width fill ] [ ruledHeader columns, ruledRows columns rows ]


{-| A ruled table's header row, for a table whose rows come apart from it (Members) -}
ruledHeader : List (RuledColumn a) -> Element Msg
ruledHeader columns =
    ruledRow line [ Font.size 12, Font.color grey ] (List.map (\c -> ruledCell c { top = 0, bottom = 6, left = 0, right = 16 } (text c.label)) columns)


{-| A ruled table's rows; each is grey while hovered, as the list's are -}
ruledRows : List (RuledColumn a) -> List a -> Element Msg
ruledRows columns rows =
    column [ width fill, Font.size 14 ]
        (List.map
            (\r ->
                ruledRow hairline
                    [ htmlAttribute (Html.Attributes.class "ruled-row"), mouseOver [ Background.color wash ] ]
                    (List.map (\c -> ruledCell c { top = 5, bottom = 5, left = 0, right = 16 } (c.view r)) columns)
            )
            rows
        )


ruledCell : RuledColumn a -> { top : Int, bottom : Int, left : Int, right : Int } -> Element Msg -> Element Msg
ruledCell c pad content =
    el [ width c.width, centerY, paddingEach pad, htmlAttribute (Html.Attributes.style "min-width" "0") ] content


ruledRow : Color -> List (Attribute Msg) -> List (Element Msg) -> Element Msg
ruledRow color attrs =
    row ([ width fill, Border.widthEach { bottom = 1, top = 0, left = 0, right = 0 }, Border.color color ] ++ attrs)


mono : String -> Element msg
mono s =
    el [ Font.family [ Font.monospace ], Font.size 12 ] (text s)


monoLine : String -> Element msg
monoLine =
    oneLine [ Font.family [ Font.monospace ], Font.size 12 ]


{-| Wide enough for the longest constant, in monospace, and for the Constant header -}
codeWidth : List T.EnumConst -> Int
codeWidth values =
    values |> List.map (.const >> T.showConst >> String.length) |> List.maximum |> Maybe.withDefault 4 |> (\n -> max 72 (min 260 (n * 8 + 16)))


{-| The primitives merged over an item type's lineage, while editing it: what each is, and
the item types that declare it, where an inherited one is edited -}
usedByView : Model -> String -> Element Msg
usedByView model name =
    column [ width fill, spacing 12 ]
        [ row [ spacing 6, Font.size 12 ]
            [ el [ pointer, Font.color linkBlue, mouseOver [ Font.color linkHover ], Events.onClick (Drill ("contains*:" ++ name) name) ]
                (text ("List every schema that contains " ++ name ++ ", at any depth"))
            ]
        , case Dict.get name model.usedBy.users of
            Just [] ->
                el [ Font.color grey ] (text "No schema uses this one.")

            _ ->
                usersTree model name
        ]


usersTree : Model -> String -> Element Msg
usersTree model name =
    case Dict.get name model.usedBy.users of
        Nothing ->
            el [ Font.color grey ] (text "Loading…")

        Just users ->
            column [ spacing 6 ]
                (List.map
                    (\u ->
                        let
                            open =
                                Set.member u.name model.usedBy.open
                        in
                        column [ spacing 6 ]
                            [ row [ spacing 8 ]
                                [ el [ pointer, width (px 14), Font.color grey, Events.onClick (ToggleUsers u.name) ]
                                    (disclosure open)
                                , schemaLink ("contains:" ++ name) u.name
                                , el [ Font.color grey, Font.size 12 ] (text (relationLabel u.relation))
                                , kindTag u.kind
                                ]
                            , if open then
                                case Dict.get u.name model.usedBy.users of
                                    Just [] ->
                                        el [ paddingEach { left = 24, top = 0, right = 0, bottom = 0 }, Font.color grey, Font.size 12 ] (text "used by no other schema")

                                    _ ->
                                        el [ paddingEach { left = 24, top = 0, right = 0, bottom = 0 } ] (usersTree model u.name)

                              else
                                none
                            ]
                    )
                    users
                )



-- Example


exampleView : Model -> String -> Element Msg
exampleView model name =
    let
        example =
            model.example
    in
    column (width fill :: spacing 12 :: restOfHeight)
        [ wrappedRow [ spacing 12 ]
            [ -- where the OpenAPI tab has it
              button [] (Deliver "download") "Download"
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
                codeBox "example" (Deliver "copy") "Copy the whole example" <|
                    column [ Font.family [ Font.monospace ], Font.size 12, spacing 2 ]
                        (jsonLines example.collapsed 0 [] Nothing ( name, False ) value True)

            ( Nothing, Nothing ) ->
                el [ Font.color grey ] (text "Generating…")
        ]


-- YAML


definitionView : Model -> Element Msg
definitionView model =
    let
        definition =
            model.definition
    in
    column (width fill :: spacing 12 :: restOfHeight)
        [ row [ spacing 12, width fill ]
            [ button [] (DeliverDefinition "download") "Download"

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
                codeBox "definition" (DeliverDefinition "copy") "Copy the whole definition" <|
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



-- Code boxes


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



cssColor : Color -> String
cssColor c =
    let
        rgba =
            toRgb c

        channel x =
            String.fromInt (round (x * 255))
    in
    "rgb(" ++ channel rgba.red ++ ", " ++ channel rgba.green ++ ", " ++ channel rgba.blue ++ ")"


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



-- Changes


{-| The review before saving: the change log, and the edits, any of which can be taken back
with the edits that depend on it. Compared with another taxonomy instead, the edits that
would make the workspace match it, to bring in. -}
changesView : Model -> Workspace -> List (Element Msg)
changesView model ws =
    let
        p =
            currentParamsOr model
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
    , compareChooser model ws p
    ]
        ++ (case p.compare of
                Just other ->
                    comparedView model ws other

                Nothing ->
                    ownChangesView model ws
           )


{-| Compare with: the workspace's source (its own changes), the taxonomy repository's
default branch, the other open workspaces, or any branch, tag, commit or pull request -}
compareChooser : Model -> Workspace -> Params -> Element Msg
compareChooser model ws p =
    let
        ( owner, repo ) =
            taxonomyOwnerAndName model

        defaultBranch =
            GitHub { owner = owner, repo = repo, ref = defaultBranchOf model owner repo |> Maybe.withDefault "main" }

        others =
            (defaultBranch :: List.map .source (Dict.values model.workspaces))
                ++ (case p.compare of
                        Just c ->
                            [ c ]

                        Nothing ->
                            []
                   )
                |> List.filter ((/=) ws.source)
                |> List.foldl
                    (\src acc ->
                        if List.member src acc then
                            acc

                        else
                            acc ++ [ src ]
                    )
                    []

        selected =
            case ( model.compareOther, p.compare ) of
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
        , if model.compareOther then
            column [ spacing 6, width fill, paddingEach { top = 0, bottom = 0, left = 32, right = 0 } ]
                [ Element.map InCompareForm
                    (sourceFields { model | sourceForm = model.compareForm, compareForm = model.sourceForm } "compare" "Compare")
                , paragraph [ Font.color grey, Font.size 12 ]
                    [ text "Paste a link to a GitHub branch into any field to fill all three, or a link to a pull request to compare with it." ]
                ]

          else
            none
        ]


{-| What a comparison is with, in words: an open workspace by its tab's title -}
compareTitle : Model -> Source -> String
compareTitle model src =
    case ( Dict.get (Route.dbName src) model.workspaces, src ) of
        ( Just w, _ ) ->
            w.title

        ( Nothing, Local _ ) ->
            "a file that is no longer open"

        ( Nothing, Bundled ) ->
            "the bundled file"

        ( Nothing, GitHub g ) ->
            gitHubTitle model g ++ " on GitHub"

        ( Nothing, Pull _ ) ->
            "pull request " ++ sourceTitle model src


compareLabel : Model -> Source -> String
compareLabel model src =
    if Dict.member (Route.dbName src) model.workspaces then
        compareTitle model src ++ " (open)"

    else
        case src of
            GitHub g ->
                if g.owner ++ "/" ++ g.repo == model.taxonomyRepo then
                    g.ref ++ " of " ++ model.taxonomyRepo

                else
                    compareTitle model src

            _ ->
                compareTitle model src


{-| The edits that would make the workspace match the other taxonomy, with boxes to choose
the ones to bring in -}
comparedView : Model -> Workspace -> Source -> List (Element Msg)
comparedView model ws other =
    let
        title =
            compareTitle model other
    in
    [ fromTo ws.title title
    , paragraph [ Font.color grey ]
        [ text ("The edits that would make " ++ ws.title ++ " match " ++ title ++ ". Untick the ones to leave out; the edits that need one go with it.") ]
    , case model.compareError of
        Just e ->
            paragraph [ Font.color red ] [ text e ]

        Nothing ->
            none
    ]
        ++ (case model.compared of
                Just c ->
                    if c.db /= Route.dbName ws.source || c.with /= other then
                        [ el [ Font.color grey ] (text "Comparing…") ]

                    else if List.isEmpty c.changes.edits then
                        [ el [ Font.color grey ] (text ("Nothing to bring in: " ++ ws.title ++ " matches " ++ title ++ ".")) ]

                    else
                        let
                            ticked =
                                List.length c.changes.edits - List.length model.unticked
                        in
                        [ section "Change log"
                            [ column [ spacing 6, width fill ] (List.map (\sentence -> paragraph [] [ text ("• " ++ sentence) ]) c.changes.log)
                            , button [] (CopyLog c.changes.log) "Copy as Markdown"
                            ]
                        , countedSection "Edits" (List.length c.changes.edits)
                            [ row [ spacing 12 ]
                                [ if ticked == 0 then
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
                                                , checked = not (List.member i model.unticked)
                                                , label = Input.labelRight [ width fill ] (paragraph [] [ text (describeEdit e) ])
                                                }
                                            )
                                    )
                                    c.changes.edits
                                )
                            ]
                        ]

                Nothing ->
                    if model.compareError == Nothing then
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
ownChangesView : Model -> Workspace -> List (Element Msg)
ownChangesView model ws =
    [ fromTo
        (case ( ws.pull, ws.baseUnreadable ) of
            ( Just pr, False ) ->
                "where its branch left " ++ pr.baseRef

            _ ->
                "where it was opened"
        )
        ws.title
    , case model.changesError of
        Just e ->
            paragraph [ Font.color red ] [ text e ]

        Nothing ->
            none
    ]
        ++ (case model.changes of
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
                                model.showEdits || model.confirmRevert /= Nothing
                          in
                          -- the log says it for the reader; the edits, one by one, are for taking one back
                          column [ width fill, spacing 8 ]
                            [ row [ spacing 12 ]
                                [ countedHeading "Edits" (List.length c.edits)
                                , if model.confirmRevert /= Nothing then
                                    none

                                  else if shown then
                                    actionLink linkBlue (ShowEdits False) "Hide"

                                  else
                                    actionLink linkBlue (ShowEdits True) "Show, to take one back"
                                ]
                            , if shown then
                                editsList model c

                              else
                                none
                            ]
                        ]
           )


{-| The workspace's own edits, each of which can be taken back with those that need it -}
editsList : Model -> Changes -> Element Msg
editsList model c =
    column [ width fill, spacing 8 ]
      [ case model.confirmRevert of
          Just indexes ->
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

          Nothing ->
              none
      , column [ width fill, spacing 2 ]
          (List.indexedMap
              (\i e ->
                  let
                      marked =
                          Maybe.map (List.member i) model.confirmRevert |> Maybe.withDefault False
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
                      , rowAction red (AskRevert i) "Take back"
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
