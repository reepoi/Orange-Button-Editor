module EditTest exposing (suite)

{-| Edit.encode produces exactly the shared fixtures of encoded edits, which the core tests
apply (core/test/fixtures/edits.json). -}

import Edit exposing (Edit(..), Relation(..))
import Expect
import Fixtures
import Json.Decode as D
import Json.Encode as E
import Test exposing (Test, describe, test)


expected : List ( String, Edit )
expected =
    [ ( "create an item type that composes another"
      , CreateSchema { name = "FixturePowerItemType", kind = "item_type", references = [ ( AllOf, "PowerItemType" ) ] }
      )
    , ( "declare the primitive to narrow"
      , UpsertItemTypeProperty "FixturePowerItemType"
            { prop = "Unit", jsonType = "string", isArray = False, format = Nothing, pattern = Nothing, uniqueItems = False, required = True }
      )
    , ( "narrow its units to one"
      , UpsertEnumConst "FixturePowerItemType" { field = "Unit", const = E.string "kW", title = "Kilowatt", description = "" }
      )
    , ( "create an item type with its first primitive"
      , Compound
            [ CreateSchema { name = "FixtureCodeItemType", kind = "item_type", references = [] }
            , UpsertItemTypeProperty "FixtureCodeItemType"
                { prop = "Value", jsonType = "string", isArray = False, format = Nothing, pattern = Nothing, uniqueItems = False, required = True }
            ]
      )
    , ( "declare a second primitive"
      , UpsertItemTypeProperty "FixtureCodeItemType"
            { prop = "Unit", jsonType = "string", isArray = False, format = Nothing, pattern = Nothing, uniqueItems = False, required = False }
      )
    , ( "add an enumeration constant"
      , UpsertEnumConst "FixtureCodeItemType" { field = "Unit", const = E.string "Digits", title = "Digits", description = "Only digits" }
      )
    , ( "constrain another primitive by an enumeration constant"
      , UpsertEnumConstProp "FixtureCodeItemType" "Unit" (E.string "Digits") { prop = "Value", format = Nothing, pattern = Just "^[0-9]+$" }
      )
    , ( "remove the constraint", RemoveEnumConstProp "FixtureCodeItemType" "Unit" (E.string "Digits") "Value" )
    , ( "remove the enumeration constant", RemoveEnumConst "FixtureCodeItemType" "Unit" (E.string "Digits") )
    , ( "remove a primitive", RemoveItemTypeProperty "FixtureCodeItemType" "Unit" )
    , ( "create an element"
      , CreateSchema { name = "FixtureCount", kind = "element", references = [ ( AllOf, "IntegerItemType" ) ] }
      )
    , ( "add a number enumeration constant"
      , CreateSchema { name = "FixtureLevelItemType", kind = "item_type", references = [ ( AllOf, "IntegerItemType" ) ] }
      )
    , ( "declare an inherited primitive too"
      , UpsertItemTypeProperty "FixtureLevelItemType"
            { prop = "Value", jsonType = "integer", isArray = False, format = Nothing, pattern = Nothing, uniqueItems = False, required = True }
      )
    , ( "enumeration constant with an integer const"
      , UpsertEnumConst "FixtureLevelItemType" { field = "Value", const = E.int 3, title = "Three", description = "" }
      )
    , ( "set a description", SetDescription "FixtureCount" "How many there are" )
    , ( "set usage tips", SetUsageTips "FixtureCount" "Count whole items only." )
    , ( "deprecate", SetDeprecated "FixtureCount" True )
    , ( "add a member", AddReference { parent = "Device", relation = Properties, child = "FixtureCount" } )
    , ( "remove a member", RemoveReference { parent = "Device", relation = Properties, child = "FixtureCount" } )
    , ( "rename a schema", RenameSchema "FixtureCount" "FixtureTally" )
    , ( "delete a schema", DeleteSchema "FixtureTally" )
    , ( "make an array's items any of", SetRelation { parent = "Devices", from = AllOf, to = AnyOf } )
    , ( "give an object variants", AddReference { parent = "Project", relation = AnyOf, child = "Site" } )
    , ( "make an object's variants one of", SetRelation { parent = "Project", from = AnyOf, to = OneOf } )
    ]


{-| JSON with object keys sorted, so key order does not matter -}
normalize : D.Value -> String
normalize value =
    E.encode 0 (canonical value)


canonical : D.Value -> E.Value
canonical value =
    case D.decodeValue (D.keyValuePairs D.value) value of
        Ok pairs ->
            if isObject value then
                E.object (pairs |> List.sortBy Tuple.first |> List.map (Tuple.mapSecond canonical))

            else
                value

        Err _ ->
            case D.decodeValue (D.list D.value) value of
                Ok items ->
                    E.list canonical items

                Err _ ->
                    value


isObject : D.Value -> Bool
isObject value =
    case D.decodeValue (D.list D.value) value of
        Ok _ ->
            False

        Err _ ->
            case D.decodeValue (D.keyValuePairs D.value) value of
                Ok _ ->
                    True

                Err _ ->
                    False


suite : Test
suite =
    case D.decodeString (D.list (D.map2 Tuple.pair (D.field "name" D.string) (D.field "edit" D.value))) Fixtures.json of
        Err e ->
            test "the fixtures parse" (\_ -> Expect.fail (D.errorToString e))

        Ok fixtures ->
            describe "Edit.encode produces the shared fixtures"
                (test "the same fixtures, in the same order"
                    (\_ -> Expect.equal (List.map Tuple.first expected) (List.map Tuple.first fixtures))
                    :: List.map2
                        (\( name, json ) ( _, edit ) -> test name (\_ -> Expect.equal (normalize json) (normalize (Edit.encode edit))))
                        fixtures
                        expected
                )
