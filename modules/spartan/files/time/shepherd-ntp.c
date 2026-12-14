/* SPDX-License-Identifier: GPL-2.0-or-later */
#include <sys/timex.h>
#include <sys/wait.h>

static const gchar *ntp_service (void) { return "chronyd"; }

static gboolean
ntp_command (const gchar *action, gboolean status_only, GError **error)
{
    gchar *argv[] = { "@NTP_CONTROL@", (gchar *) action, NULL };
    gint status = 0;
    if (!g_spawn_sync (NULL, argv, NULL, 0, NULL, NULL, NULL, NULL, &status, error))
        return FALSE;
    if (status_only && WIFEXITED (status) && WEXITSTATUS (status) == 1)
        return FALSE;
    return g_spawn_check_wait_status (status, error);
}

static gboolean service_started (const gchar *service, GError **error)
{ return ntp_command ("status", TRUE, error); }
static gboolean service_enable (const gchar *service, GError **error)
{ return ntp_command ("start", FALSE, error); }
static gboolean service_disable (const gchar *service, GError **error)
{ return ntp_command ("stop", FALSE, error); }

static gboolean
update_ntp_state (gpointer unused)
{
    struct timex tx = { 0 };
    gboolean synced = adjtimex (&tx) >= 0 && !(tx.status & STA_UNSYNC);
    openrc_settingsd_timedated_timedate1_set_can_ntp (timedate1, TRUE);
    openrc_settingsd_timedated_timedate1_set_ntp (timedate1, service_started ("chronyd", NULL));
    openrc_settingsd_timedated_timedate1_set_ntpsynchronized (timedate1, synced);
    return G_SOURCE_CONTINUE;
}
