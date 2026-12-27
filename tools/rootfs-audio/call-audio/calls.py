#!/usr/bin/python3
# SPDX-License-Identifier: GPL-2.0-only
"""Route MD1 speech for active ModemManager calls on Xiaomi 14T."""
import logging
import os
import signal
from contextlib import ExitStack

import dbus

from speech import conversation, startup

MM = 'org.freedesktop.ModemManager1'
ROOT = '/org/freedesktop/ModemManager1'
MODEM = MM + '.Modem'
VOICE = MODEM + '.Voice'
CALL = MM + '.Call'
# callaudiod holds the mute button state of the Phosh dialer
CALL_AUDIO = 'org.mobian_project.CallAudio'
CALL_AUDIO_PATH = '/org/mobian_project/CallAudio'
MIC_OFF = 0
SPEAKER_ON = 1
PROPS = 'org.freedesktop.DBus.Properties'
# ModemManager-enums.h. Outgoing ringback needs only the downlink.
RINGING_OUT, ACTIVE = 2, 4


def call_state(bus):
    """Only keep the states of calls from this board's internal modem."""
    manager = bus.get_object(MM, ROOT, introspect=False)
    objects = manager.GetManagedObjects(
        dbus_interface='org.freedesktop.DBus.ObjectManager', timeout=2)
    states = set()
    for interfaces in objects.values():
        if interfaces.get(MODEM, {}).get('PrimaryPort') != 'ttyCCCI0':
            continue
        for path in interfaces.get(VOICE, {}).get('Calls', []):
            call = bus.get_object(MM, path, introspect=False)
            try:
                states.add(int(call.Get(CALL, 'State', dbus_interface=PROPS, timeout=1)))
            except dbus.DBusException as error:
                # The object can disappear before Voice.Calls is updated.
                if error.get_dbus_name() not in ('org.freedesktop.DBus.Error.UnknownMethod',
                                                 'org.freedesktop.DBus.Error.UnknownObject'):
                    raise
    if ACTIVE in states:
        return ACTIVE
    if RINGING_OUT in states:
        return RINGING_OUT
    return None


class Audio:
    def __init__(self, fd, memory):
        self.fd = fd
        self.memory = memory
        self.stack = ExitStack()
        self.mute = None
        self.muted = None
        self.loud = False

    def close(self):
        if self.mute is not None:
            self.mute = None
            self.stack.close()
            logging.info('speech closed')

    def sync(self, state, muted, loud):
        if state not in (RINGING_OUT, ACTIVE):
            self.close()
            return
        muted = state != ACTIVE or muted
        if self.mute is None:
            self.mute, self.hands_free = self.stack.enter_context(
                conversation(self.fd, muted, self.memory))
            self.loud = False
            logging.info('speech connected')
        elif self.muted != muted:
            self.mute(muted)
        self.muted = muted
        if self.loud != loud:
            self.hands_free(loud)
            self.loud = loud
            logging.info('hands-free %s', 'on' if loud else 'off')


def main():
    from dbus.mainloop.glib import DBusGMainLoop
    from gi.repository import GLib, GLibUnix

    logging.basicConfig(level=logging.INFO, format='%(message)s')
    names = os.getenv('LISTEN_FDNAMES', '').split(':')
    if names[0] != 'speech' or os.getenv('LISTEN_PID') != str(os.getpid()):
        raise RuntimeError('expected ccci_aud via systemd OpenFile')
    fd = 3
    memory = 4 if names[1:] == ['parameters'] else None
    os.set_inheritable(fd, False)
    os.set_blocking(fd, False)
    startup(fd)
    audio = Audio(fd, memory)
    DBusGMainLoop(set_as_default=True)
    bus = dbus.SystemBus()
    loop = GLib.MainLoop()
    session = None
    timer = None

    def dialer_state():
        nonlocal session
        if session is None or not session.get_is_connected():
            session = dbus.SessionBus()
            session.set_exit_on_disconnect(False)
            session.add_signal_receiver(refresh, 'PropertiesChanged', PROPS,
                                        CALL_AUDIO, CALL_AUDIO_PATH)
        daemon = session.get_object(CALL_AUDIO, CALL_AUDIO_PATH, introspect=False)
        mic, speaker = (int(daemon.Get(CALL_AUDIO, name, dbus_interface=PROPS, timeout=1))
                        for name in ('MicState', 'SpeakerState'))
        return mic == MIC_OFF, speaker == SPEAKER_ON

    def refresh(*args):
        nonlocal timer
        try:
            state = call_state(bus) if bus.name_has_owner(MM) else None
            muted, loud = True, False
            if state == ACTIVE:
                try:
                    muted, loud = dialer_state()
                except dbus.DBusException:
                    logging.warning('callaudiod unavailable, keeping microphone muted')
            audio.sync(state, muted, loud)
            if audio.mute is not None and timer is None:
                timer = GLib.timeout_add_seconds(2, check_active)
        except Exception:
            logging.exception('cannot update call audio')
            audio.close()

    def check_active():
        nonlocal timer
        if audio.mute is None:
            timer = None
            return False
        refresh()
        return True

    bus.set_exit_on_disconnect(False)
    bus.add_signal_receiver(refresh, 'StateChanged', CALL, MM)
    for event in ('CallAdded', 'CallDeleted'):
        bus.add_signal_receiver(refresh, event, VOICE, MM)
    bus.add_signal_receiver(refresh, 'NameOwnerChanged', 'org.freedesktop.DBus',
                            'org.freedesktop.DBus', arg0=MM)
    bus.call_on_disconnection(lambda _: loop.quit())
    GLibUnix.signal_add(GLib.PRIORITY_DEFAULT, signal.SIGTERM, loop.quit)
    try:
        logging.info('watching MD1 calls')
        refresh()
        loop.run()
    finally:
        audio.close()


if __name__ == '__main__':
    main()
