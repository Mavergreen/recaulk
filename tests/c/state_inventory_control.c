/* spec: tests/state-inventory.sh -- a member with state build/state-inventory.txt does not list: a file static and a
 * function-local one, which the test must name. Never in librecaulk.a. */
static int state_inventory_control_file;

int state_inventory_control(void) {
    static int calls;
    return ++calls + ++state_inventory_control_file;
}
