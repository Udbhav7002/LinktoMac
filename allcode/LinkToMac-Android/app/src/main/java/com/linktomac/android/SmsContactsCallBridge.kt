package com.linktomac.android

import android.annotation.SuppressLint
import android.content.Context
import android.content.Intent
import android.media.AudioManager
import android.net.Uri
import android.provider.ContactsContract
import android.provider.Telephony
import android.telecom.TelecomManager
import android.telephony.SmsManager
import android.util.Log
import org.json.JSONArray
import org.json.JSONObject

object SmsContactsCallBridge {

    private const val TAG = "SmsContactsCallBridge"

    @SuppressLint("Range")
    fun syncSmsAndContactsToMac(context: Context) {
        val contactsMap = mutableMapOf<String, String>()
        val contactsArray = JSONArray()

        // 1. Load Contacts
        try {
            context.contentResolver.query(
                ContactsContract.CommonDataKinds.Phone.CONTENT_URI,
                arrayOf(
                    ContactsContract.CommonDataKinds.Phone.CONTACT_ID,
                    ContactsContract.CommonDataKinds.Phone.DISPLAY_NAME,
                    ContactsContract.CommonDataKinds.Phone.NUMBER
                ),
                null, null,
                ContactsContract.CommonDataKinds.Phone.DISPLAY_NAME + " ASC"
            )?.use { cursor ->
                var count = 0
                while (cursor.moveToNext() && count < 200) {
                    val id = cursor.getString(0) ?: ""
                    val name = cursor.getString(1) ?: ""
                    val number = cursor.getString(2)?.replace(" ", "") ?: ""
                    if (number.isNotEmpty()) {
                        contactsMap[number] = name
                        contactsArray.put(JSONObject().apply {
                            put("id", "$id-$number")
                            put("name", name)
                            put("phoneNumber", number)
                        })
                        count++
                    }
                }
            }
        } catch (e: Exception) {
            // Permission-denied must degrade to an EMPTY-but-valid snapshot,
            // and tell the user why the Mac side looks empty.
            Log.w(TAG, "Contacts query failed: ${e.message}")
            if (e is SecurityException) {
                LinkConnectionService.statusMessage =
                    StatusCatalog.S.PERMISSION_CONTACTS
            }
        }

        // 2. Load Recent SMS Messages & Group by Address
        val threadsMap = linkedMapOf<String, MutableList<JSONObject>>()
        try {
            context.contentResolver.query(
                Telephony.Sms.CONTENT_URI,
                arrayOf(
                    Telephony.Sms._ID,
                    Telephony.Sms.ADDRESS,
                    Telephony.Sms.BODY,
                    Telephony.Sms.DATE,
                    Telephony.Sms.TYPE
                ),
                null, null,
                Telephony.Sms.DATE + " DESC LIMIT 120"
            )?.use { cursor ->
                while (cursor.moveToNext()) {
                    val id = cursor.getString(0) ?: ""
                    val addr = cursor.getString(1) ?: "Unknown"
                    val body = cursor.getString(2) ?: ""
                    val date = cursor.getLong(3)
                    val type = cursor.getInt(4)
                    val isIncoming = (type == Telephony.Sms.MESSAGE_TYPE_INBOX)

                    val msgJson = JSONObject().apply {
                        put("id", id)
                        put("address", addr)
                        put("body", body)
                        put("date", date)
                        put("isIncoming", isIncoming)
                    }
                    threadsMap.getOrPut(addr) { mutableListOf() }.add(0, msgJson)
                }
            }
        } catch (e: Exception) {
            Log.w(TAG, "SMS query failed: ${e.message}")
            if (e is SecurityException) {
                LinkConnectionService.statusMessage =
                    StatusCatalog.S.PERMISSION_SMS
            }
        }

        val threadsArray = JSONArray()
        for ((addr, messages) in threadsMap) {
            val lastMsg = messages.lastOrNull()
            val contactName = contactsMap[addr] ?: addr
            threadsArray.put(JSONObject().apply {
                put("id", addr)
                put("contactName", contactName)
                put("address", addr)
                put("lastMessage", lastMsg?.optString("body") ?: "")
                put("timestamp", lastMsg?.optLong("date") ?: System.currentTimeMillis())
                put("messages", JSONArray(messages))
            })
        }

        val frame = WireProtocol.packJson("SMS_THREADS_SYNC") {
            put("smsThreads", threadsArray)
            put("contacts", contactsArray)
        }
        LinkConnectionService.instance?.sendRawFrame(frame)
    }

    fun sendSms(context: Context, address: String, body: String, msgId: String = "") {
        try {
            val smsManager = context.getSystemService(SmsManager::class.java)
            smsManager.sendTextMessage(address, null, body, null, null)
            // T11 (Mac fixlist): the Mac's optimistic bubble stays "Sending…"
            // until a verdict arrives keyed by its msgId.
            if (msgId.isNotEmpty()) {
                LinkConnectionService.instance?.sendRawFrame(WireProtocol.packJson(
                    type = "SMS_SENT",
                    payloadMap = mapOf("msgId" to msgId)
                ))
            }
        } catch (e: Exception) {
            Log.w(TAG, "SMS send to $address failed: ${e.message}")
            // Raw exception text (radio state, invalid numbers) must never
            // reach the status line — map to one honest, jargon-free line.
            LinkConnectionService.statusMessage =
                StatusCatalog.smsFailure(e.message ?: e.javaClass.simpleName)
            if (msgId.isNotEmpty()) {
                LinkConnectionService.instance?.sendRawFrame(WireProtocol.packJson(
                    type = "SMS_FAILED",
                    payloadMap = mapOf("msgId" to msgId)
                ))
            }
        }
    }

    // MARK: - Call Controls (Cellular Audio Remains on Phone)
    @SuppressLint("MissingPermission")
    fun handleCallAction(context: Context, action: String, number: String, smsReply: String) {
        val tm = context.getSystemService(Context.TELECOM_SERVICE) as TelecomManager
        try {
            when (action) {
                "ANSWER" -> tm.acceptRingingCall()
                "DECLINE", "END" -> tm.endCall()
                "DECLINE_WITH_SMS" -> {
                    tm.endCall()
                    if (number.isNotEmpty() && smsReply.isNotEmpty()) {
                        sendSms(context, number, smsReply)
                    }
                }
                "DIAL" -> {
                    if (number.isNotEmpty()) {
                        val callIntent = Intent(Intent.ACTION_CALL, Uri.parse("tel:$number")).apply {
                            addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                        }
                        context.startActivity(callIntent)
                    }
                }
                "MUTE" -> toggleCallMute(context)
                else -> Log.i(TAG, "Ignoring unknown call action '$action'")
            }
        } catch (e: Exception) {
            Log.w(TAG, "Call action '$action' failed: ${e.message}")
            LinkConnectionService.statusMessage =
                StatusCatalog.S.PERMISSION_PHONE
        }
    }

    /** Mac-side call HUD mute toggle. TelecomManager.setMuted was removed from
     *  recent SDKs and is system-only anyway, so toggle the microphone mute
     *  the dialer respects (best effort, logged when unavailable). */
    private fun toggleCallMute(context: Context) {
        try {
            val audioManager = context.getSystemService(Context.AUDIO_SERVICE) as AudioManager
            audioManager.isMicrophoneMute = !audioManager.isMicrophoneMute
        } catch (e: Exception) {
            Log.w(TAG, "Call mute failed: ${e.message}")
        }
    }
}
