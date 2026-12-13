def count: type == "number" and . >= 0 and floor == .;
def first_id: [capture("CK267_ASSERT_(?<id>[A-Z_]+)")? | .id][0] // "UNCLASSIFIED";
if type != "object" or ([.passedTests, .failedTests, .skippedTests] | all(count) | not)
then error("invalid result counts")
else {
  passedTests, failedTests, skippedTests,
  failures: [ (.testFailures // [])[] | (.failureText // "" | strings | first_id) ]
}
end
