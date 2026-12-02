/* SPDX-License-Identifier: CC0-1.0 */
#include <e_lib.h>

/* Fixed local SRAM mailbox, outside this small program's code/data. */
volatile unsigned result __attribute__((section(".mailbox"))) = 0;

int main(void)
{
    result = e_get_coreid();
    for (;;)
        __asm__ volatile ("idle");
}
